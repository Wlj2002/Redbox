// Browser adapter for the same annotation model used by the Mac editor.
// No storage, analytics, service workers, native bridge or remote content.
let sourceName = '', exportedState = '', importing = false, manualPNG = null;
const fileInput = $('#file'), shortcuts = $('#shortcuts'), copyDialog = $('#manualCopy');
const inDialog = () => shortcuts.open || copyDialog.open;
const stateKey = () => JSON.stringify([items, crop, opts]);
const modified = () => !!F && (stateKey() !== exportedState || !!entry || !!drag);
const headline = () => $('#top').offsetHeight;
const footerSpace = () => innerHeight < 606 ? 12 : 44;

function layout(){
  if (!F) return;
  const a = current(), r = a && bounds(a);
  const h = tools.offsetHeight;
  place(tools,(innerWidth-tools.offsetWidth)/2,innerHeight-h-footerSpace());
  info.hidden = !r || !styles.hidden || !!entry;
  if (!info.hidden) {
    $('#measure b').textContent = Math.round(r.w)+' × '+Math.round(r.h)+' px';
    const top = F.y+r.y/F.r, bottom = top+r.h/F.r;
    const ceiling = headline()+8, floor = tools.offsetTop-10, bar = info.offsetHeight;
    const y = top-10-bar >= ceiling ? top-10-bar :
      bottom+bar+10 < floor ? bottom+10 : clamp(top+8,ceiling,floor-bar);
    place(info,F.x+r.x/F.r,y);
  }
  if (!styles.hidden) place(styles,B.style.getBoundingClientRect().left+18-styles.offsetWidth/2,
      tools.offsetTop-styles.offsetHeight-9);
  hint.hidden = !!r || items.length > 0 || !styles.hidden || !!crop || !!entry || tool !== 'rect';
  tools.style.visibility = styles.style.visibility = drag ? 'hidden' : 'visible';
}

function fitPhoto(){
  const top = headline(), gap = innerWidth < 600 ? 12 : 24;
  const width = Math.max(1,innerWidth-2*gap);
  const height = Math.max(1,innerHeight-top-2*gap-tools.offsetHeight-footerSpace());
  const r = Math.max(W/width,H/height,0.5);
  F = {r, w:W/r,h:H/r,x:(innerWidth-W/r)/2,y:top+gap+(height-H/r)/2};
  Object.assign(stage.style,{left:F.x+'px',top:F.y+'px',width:F.w+'px',height:F.h+'px'});
  layout();
}
function resetEditor(){
  if (raf) cancelAnimationFrame(raf);
  raf = 0;
  tooltip(); clearHover();
  writing.value = ''; writing.hidden = true;
  styles.hidden = info.hidden = true;
  vision = []; edges = () => [];
  style = {...defaults}; opts = {numbered:true,shade:0,shadow:false};
  tool = 'rect'; auto = true; dirty = true; locked = false; selected = -1;
  items = []; historyBack = []; historyNext = [];
  drag = entry = styleBefore = guideX = guideY = crop = null;
  F = null; photo = null; sourceName = exportedState = '';
  for (const c of [base,guide]) c.width = c.height = 1;
  document.body.classList.remove('editing','bare');
  $('#name').textContent = $('#resolution').textContent = '';
}
function backHome(){
  if (!F || locked || importing || (modified() && !confirm('还有未导出的标注，确定放弃并返回吗？'))) return;
  resetEditor();
  $('#openImage').focus({preventScroll:true});
}
function prepareImport(){
  if (importing || locked || inDialog() || drag) return false;
  if (modified() && !confirm('打开新图片会替换未导出的标注，是否继续？')) return false;
  importing = true;
  return true;
}
async function openBlob(blob, name){
  const path = URL.createObjectURL(blob);
  const next = new Image();
  try {
    await new Promise((resolve,reject) => {
      next.onload = resolve; next.onerror = reject; next.src = path;
    });
    const w = next.naturalWidth, h = next.naturalHeight;
    if (!w || !h || w*h > 33554432 || Math.max(w,h)>16384) {
      notice('图片尺寸过大，请先缩小后再打开。');
      return;
    }
    resetEditor();
    sourceName = name || '截图.png';
    photo = next;
    W = w; H = h; S = clamp(Math.max(W/1400,H/900),1,3);
    document.body.classList.add('editing');
    $('#name').textContent = sourceName;
    $('#resolution').textContent = w+' × '+h+' px';
    for (const c of [base,guide]) { c.width = W; c.height = H; }
    fitPhoto(); sync(); draw(); exportedState = stateKey();
    // Browsers can silently refuse a backing store on memory-constrained devices.
    ink.getImageData(0,0,1,1);
    document.activeElement?.blur?.();
    setTimeout(() => { if (photo === next && auto) prepareEdges(); },25);
  } catch {
    if (photo === next) resetEditor();
    notice('图片无法打开，请尝试较小的 PNG、JPG 或 WebP 图片。');
  } finally { URL.revokeObjectURL(path); }
}
async function receiveFile(file){
  if (!file || !prepareImport()) return;
  try {
    if (file.size > 67108864) return notice('文件大于 64 MB，请先压缩图片。');
    // Check actual bytes. Never navigate to pasted HTML, URLs or SVG files.
    const b = new Uint8Array(await file.slice(0,12).arrayBuffer());
    const sig = String.fromCharCode(...b);
    const type = sig.startsWith('\x89PNG\r\n\x1a\n') ? 'image/png' :
      sig.startsWith('\xff\xd8\xff') ? 'image/jpeg' :
      sig.startsWith('RIFF') && sig.endsWith('WEBP') ? 'image/webp' : '';
    if (!type) return notice('请选择 PNG、JPG 或 WebP 图片。');
    await openBlob(file.slice(0,file.size,type),file.name);
  } catch { notice('文件读取失败，请重新选择图片。'); }
  finally { importing = false; }
}
function chooseFile(){
  if (importing || locked || inDialog() || drag) return;
  fileInput.value = '';
  fileInput.click();
}
function pngBlob(canvas){
  return new Promise((resolve,reject) => canvas.toBlob(
    value => value ? resolve(value) : reject(new Error('png')), 'image/png'
  ));
}
function download(blob){
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = (sourceName.replace(/\.[^.]+$/,'').replace(/[\\/:*?"<>|]/g,'_').slice(0,100) || 'Redbox')+'-标注.png';
  document.body.append(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href),60000);
}
function manualCopy(blob){
  manualPNG = blob;
  $('#resultImage').src = URL.createObjectURL(blob);
  copyDialog.showModal();
}
async function exportImage(action){
  if (!F || drag || locked || importing || inDialog()) return;
  finishText();
  locked = true;
  let surface = base;
  const revision = stateKey();
  try {
    render();
    if (crop) {
      const x = Math.max(0,Math.floor(crop.x)), y = Math.max(0,Math.floor(crop.y));
      const w = Math.min(W-x,Math.ceil(crop.x+crop.w)-x), h = Math.min(H-y,Math.ceil(crop.y+crop.h)-y);
      surface = document.createElement('canvas'); surface.width = w; surface.height = h;
      surface.getContext('2d').drawImage(base,x,y,w,h,0,0,w,h);
    }
    const pending = pngBlob(surface);
    if (action === 'save') {
      download(await pending);
      notice('已请求保存 PNG');
    } else {
      try {
        // Safari requires write() to run in the original click/keypress turn.
        await navigator.clipboard.write([new ClipboardItem({'image/png':pending})]);
        notice('图片已复制，可以直接粘贴到对话中');
      } catch { manualCopy(await pending); return; }
    }
    exportedState = revision;
  } catch { notice('生成图片失败，请缩小图片后重试。'); }
  finally {
    if (surface !== base) surface.width = surface.height = 1;
    locked = false;
    sync(); queue();
  }
}
function ensurePlaying(video){
  if (video.readyState >= 2 && video.videoWidth) return Promise.resolve();
  return new Promise((resolve,reject) => {
    const timeout = setTimeout(reject,5000);
    video.onloadeddata = () => { clearTimeout(timeout); resolve(); };
    video.onerror = () => { clearTimeout(timeout); reject(); };
  });
}
async function captureOneFrame(){
  if (!prepareImport()) return;
  let stream, timer;
  const video = document.createElement('video');
  const stop = () => {
    clearTimeout(timer);
    if (stream) stream.getTracks().forEach(track => track.stop());
    stream = null; video.srcObject = null;
  };
  window.addEventListener('pagehide', stop);
  try {
    stream = await navigator.mediaDevices.getDisplayMedia({video:true,audio:false});
    video.muted = true; video.playsInline = true; video.srcObject = stream;
    const timeout = new Promise((_,reject) => { timer = setTimeout(reject,6000); });
    await Promise.race([Promise.all([video.play(),ensurePlaying(video)]),timeout]);
    const c = document.createElement('canvas');
    c.width = video.videoWidth; c.height = video.videoHeight;
    if (!c.width || !c.height) throw new Error('empty frame');
    c.getContext('2d').drawImage(video,0,0);
    stop();
    await openBlob(await pngBlob(c),'浏览器截图.png');
  } catch {
    notice('未截取画面。也可以用系统截图后粘贴到这里。');
  } finally {
    stop();
    window.removeEventListener('pagehide', stop);
    importing = false;
  }
}
async function example(){
  if (!prepareImport()) return;
  try {
    const c = document.createElement('canvas'); c.width = 1440; c.height = 852;
    const ctx = c.getContext('2d');
    const rect = (x,y,w,h,color,r = 0) => {
      ctx.fillStyle = color; ctx.beginPath(); ctx.roundRect(x,y,w,h,r); ctx.fill();
    };
    const label = (text,x,y,size,color = '#232d40',weight = 500) => {
      ctx.font = weight+' '+size+'px -apple-system,"PingFang SC",sans-serif';
      ctx.fillStyle = color; ctx.fillText(text,x,y);
    };
    rect(0,0,c.width,c.height,'#fff');
    rect(0,0,c.width,68,'#f4f6fc');
    ['#ff7575','#eac055','#58c177'].forEach((color,index) => rect(28+index*28,25,17,17,color,9));
    label('设计小组    /    项目进度',140,43,24,'#637186');
    label('上线前检查',90,181,50,'#172338',720);
    label('查看功能验收和交付进度',90,235,27,'#606e83');
    rect(1100,145,240,76,'#285cdc',15);
    label('＋  添加任务',1135,193,28,'#fff',620);
    rect(90,300,1250,70,'#eef2f8',11);
    ['任务','分组','进度'].forEach((title,i) => label(title,[124,640,1110][i],345,25,'#576478'));
    [['整理产品文档','内容设计','已完成'],['优化截图工具栏','视觉设计','待验收'],
      ['检查键盘快捷键','交互体验','进行中'],['测试离线导出','功能验证','进行中']].forEach(([title,group,status],i) => {
      const y = 370+i*98;
      label(title,124,y+61,29); label(group,640,y+61,27,'#536582');
      rect(1094,y+24,140,51,['#def5e9','#fff0d7','#e4edff','#e4edff'][i],25);
      label(status,1125,y+59,25,['#19704e','#945510','#214fb7','#214fb7'][i],600);
      rect(90,y+97,1250,1,'#d3dbe8');
    });
    await openBlob(await pngBlob(c),'示例图.png');
    if (F) notice('试着框出「待验收」，再拖动红框的边缘。');
  } catch { notice('示例图暂时无法打开，请选择一张图片。'); }
  finally { importing = false; }
}

setup();
$('#openImage').onclick = chooseFile;
fileInput.onchange = () => receiveFile(fileInput.files[0]);
$('#example').onclick = example;
$('#return').onclick = backHome;
$('#help').onclick = () => shortcuts.showModal();
$('#copyImage').onclick = () => command('copy');
$('#saveImage').onclick = () => command('save');
$('#manualSave').onclick = () => {
  if (!manualPNG) return;
  download(manualPNG); exportedState = stateKey(); copyDialog.close();
};
copyDialog.onclose = () => {
  URL.revokeObjectURL($('#resultImage').src);
  $('#resultImage').removeAttribute('src'); manualPNG = null;
};
for (const b of document.querySelectorAll('.closeDialog')) b.onclick = () => b.closest('dialog').close();
if (typeof navigator.mediaDevices?.getDisplayMedia === 'function') {
  $('#grab').hidden = false; $('#grab').onclick = captureOneFrame;
}
if (!/Mac|iPhone|iPad/i.test(navigator.platform)) $('#pasteKey').textContent = 'Ctrl V';
document.addEventListener('paste',e => {
  if (entry || inDialog()) return;
  const file = Array.from(e.clipboardData?.files || []).find(f => f.type.startsWith('image/'));
  if (file) { e.preventDefault(); receiveFile(file); }
  else if (!F) notice('剪贴板里没有可用的图片。');
});
const indicator = $('#dropIndicator');
document.addEventListener('dragover',e => {
  e.preventDefault(); if (inDialog()) return;
  if (Array.from(e.dataTransfer?.types || []).includes('Files')) {
    e.dataTransfer.dropEffect = 'copy'; indicator.hidden = false;
  }
});
document.addEventListener('dragleave',e => { if (!e.relatedTarget) indicator.hidden = true; });
document.addEventListener('drop',e => {
  e.preventDefault(); indicator.hidden = true;
  if (!inDialog()) receiveFile(e.dataTransfer?.files[0]);
});
document.addEventListener('keydown',e => {
  if (e.isComposing || e.keyCode === 229 || inDialog() || importing) return;
  if (!entry && (e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'o') {
    e.preventDefault(); if (!e.repeat) chooseFile(); return;
  }
  if (!entry && e.key === '?' && !drag && !locked) {
    e.preventDefault(); shortcuts.showModal(); return;
  }
  if (!F || (e.target.tagName === 'BUTTON' && ['Enter',' '].includes(e.key))) return;
  if (e.target.tagName === 'INPUT' && !entry && (e.key.startsWith('Arrow') || e.key === ' ')) return;
  key(e);
},true);
window.addEventListener('resize',() => {
  if (!F) return;
  if (drag) abortDrag();
  clearHover(); fitPhoto(); queue();
});
window.addEventListener('beforeunload',e => {
  if (modified()) { e.preventDefault(); e.returnValue = ''; }
});
