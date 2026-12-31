// All geometry is in pixels of the original image. No editor UI belongs on this surface.
(() => {
  'use strict';
  const scratch = new WeakMap();
  const font = '-apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif';
  const clamp = (n, lo, hi) => Math.max(lo, Math.min(hi, n));
  const color = a => a.color || '#ff3b30';
  const ink = (a, scale) => Math.max(1, (a.width || 3) * scale);
  const spot = a => a.type === 'rect' || a.type === 'ellipse' || a.type === 'zoom';

  function surface(ctx, key, width, height) {
    let pair = scratch.get(ctx);
    if (!pair) scratch.set(ctx, pair = {});
    const c = pair[key] || (pair[key] = document.createElement('canvas'));
    if (c.width !== width) c.width = width;
    if (c.height !== height) c.height = height;
    return c.getContext('2d');
  }

  function box(a) {
    return {x: Math.min(a.x, a.x + a.w), y: Math.min(a.y, a.y + a.h),
            w: Math.abs(a.w), h: Math.abs(a.h)};
  }

  // Use clockwise subpaths throughout, so a nonzero clip keeps overlapping spots bright.
  function outline(ctx, a, scale) {
    const {x,y,w,h} = box(a);
    if (a.type === 'ellipse' || a.type === 'zoom') {
      ctx.moveTo(x+w, y+h/2);
      ctx.ellipse(x+w/2, y+h/2, w/2, h/2, 0, 0, Math.PI*2);
      ctx.closePath();
    } else if (a.round) {
      const r = Math.min(9*scale, w/3, h/3);
      ctx.moveTo(x+r, y);
      ctx.arcTo(x+w, y, x+w, y+h, r);
      ctx.arcTo(x+w, y+h, x, y+h, r);
      ctx.arcTo(x, y+h, x, y, r);
      ctx.arcTo(x, y, x+w, y, r);
      ctx.closePath();
    } else ctx.rect(x,y,w,h);
  }

  // Round outward, clip to the bitmap, and ignore all styling on privacy tools.
  function region(a, width, height) {
    const b = box(a);
    const x = Math.max(0, Math.floor(b.x)), y = Math.max(0, Math.floor(b.y));
    return [x, y, Math.max(0, Math.min(width, Math.ceil(b.x+b.w)) - x),
                  Math.max(0, Math.min(height, Math.ceil(b.y+b.h)) - y)];
  }

  function cover(ctx, masks) {
    ctx.fillStyle = '#000';
    for (const r of masks) ctx.fillRect(...r);
  }

  function redact(ctx, masks, mosaics, scale) {
    // Black out sensitive pixels before sampling even a partially overlapping mosaic.
    cover(ctx, masks);
    for (const a of mosaics) {
      const [x,y,w,h] = region(a, ctx.canvas.width, ctx.canvas.height);
      if (!w || !h) continue;
      const block = scale * clamp(3*(a.width || 3), 8, 40);
      const nx = Math.max(1, Math.floor(w/block)), ny = Math.max(1, Math.floor(h/block));
      const down = surface(ctx, 'tiles', nx, ny);
      down.fillStyle = '#000';
      down.fillRect(0,0,nx,ny);
      down.imageSmoothingQuality = 'high';
      down.drawImage(ctx.canvas, x,y,w,h, 0,0,nx,ny);
      ctx.save();
      ctx.imageSmoothingEnabled = false;
      ctx.drawImage(down.canvas, x,y,w,h);
      ctx.restore();
    }
    if (mosaics.length) cover(ctx, masks);
  }

  function badge(ctx, x, y, radius, n, tint, scale) {
    const label = String(n);
    const r = Math.max(2, radius);
    ctx.save();
    ctx.beginPath();
    ctx.arc(x,y,r,0,Math.PI*2);
    ctx.fillStyle = tint;
    ctx.fill();
    ctx.shadowColor = 'transparent';
    ctx.strokeStyle = '#fff';
    ctx.lineWidth = Math.min(scale*1.4, r/5);
    ctx.stroke();
    const rgb = /^#([a-f\d]{6})$/i.exec(tint);
    const v = rgb && parseInt(rgb[1],16);
    const luma = .299*(v>>16) + .587*((v>>8)&255) + .114*(v&255);
    ctx.fillStyle = luma >= 155 ? '#16191e' : '#fff';
    ctx.font = '700 ' + r*1.26 + 'px ' + font;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'alphabetic';
    const m = ctx.measureText(label);
    ctx.fillText(label, x, y+(m.actualBoundingBoxAscent-m.actualBoundingBoxDescent)/2, r*1.6);
    ctx.restore();
  }

  function arrow(ctx, a, scale) {
    const len = Math.hypot(a.w,a.h);
    if (!len) return;
    const head = Math.min(len*.58, Math.max(12*scale, ctx.lineWidth*4.6));
    const neck = len - head;
    const half = Math.min(ctx.lineWidth/2, head*.21);
    ctx.translate(a.x,a.y);
    ctx.rotate(Math.atan2(a.h,a.w));
    ctx.beginPath();
    ctx.moveTo(0,-half);
    ctx.lineTo(neck+head*.14,-half);
    ctx.lineTo(neck,-head*.45);
    ctx.lineTo(len,0);
    ctx.lineTo(neck,head*.45);
    ctx.lineTo(neck+head*.14,half);
    ctx.lineTo(0,half);
    ctx.arc(0,0,half,Math.PI/2,3*Math.PI/2);
    ctx.closePath();
    ctx.fill();
  }

  function stroke(ctx, points) {
    if (!points || !points.length) return;
    ctx.beginPath();
    const first = points[0], last = points[points.length-1];
    if (points.length === 1) {
      ctx.arc(...first,ctx.lineWidth/2,0,Math.PI*2);
      ctx.fill();
      return;
    }
    ctx.moveTo(...first);
    for (let i=1; i<points.length-1; ++i) {
      const [x,y] = points[i], [xx,yy] = points[i+1];
      ctx.quadraticCurveTo(x,y,(x+xx)/2,(y+yy)/2);
    }
    ctx.lineTo(...last);
    ctx.stroke();
  }

  function mark(ctx, a, scale, source, number) {
    const {x,y,w,h} = box(a);
    switch (a.type) {
      case 'rect':
      case 'ellipse':
        ctx.beginPath();
        outline(ctx, a, scale);
        if (a.fill) ctx.fill();
        else ctx.stroke();
        break;
      case 'zoom':
        if (!w || !h) return;
        ctx.beginPath();
        outline(ctx, a, scale);
        ctx.save();
        ctx.shadowColor = 'transparent';
        ctx.clip();
        ctx.drawImage(source, x+w/4,y+h/4,w/2,h/2, x,y,w,h);
        ctx.restore();
        ctx.stroke();
        break;
      case 'arrow':
        arrow(ctx,a,scale);
        break;
      case 'line':
        ctx.beginPath();
        ctx.moveTo(a.x,a.y);
        ctx.lineTo(a.x+a.w,a.y+a.h);
        ctx.stroke();
        break;
      case 'pen':
        stroke(ctx,a.points);
        break;
      case 'text':
        if (!a.text || !h || !w) return;
        ctx.font = '600 ' + h*.8 + 'px ' + font;
        ctx.textBaseline = 'middle';
        ctx.textAlign = 'left';
        ctx.fillText(a.text, x, y+h/2, w);
        break;
      case 'badge':
        badge(ctx, x+w/2, y+h/2, Math.min(w,h)/2, number, color(a), scale);
        break;
    }
  }

  window.renderRedbox = function(ctx, image, items, options = {}) {
    const {width, height} = ctx.canvas;
    const scale = options.scale || 1;
    const masks = items.filter(a=>a.type==='mask').map(a=>region(a,width,height));
    const mosaics = items.filter(a=>a.type==='mosaic');
    const privacy = masks.length + mosaics.length > 0;
    const needsSource = privacy && items.some(a=>a.type==='zoom');
    let source = image;
    // Only allocate a second full-size surface for lenses that need a sanitized source.
    if (needsSource) {
      const safe = surface(ctx, 'safe', width, height);
      safe.clearRect(0,0,width,height);
      safe.drawImage(image,0,0,width,height);
      redact(safe,masks,mosaics,scale);
      source = safe.canvas;
    }

    ctx.save();
    try {
      ctx.setTransform(1,0,0,1,0,0);
      ctx.globalAlpha = 1;
      ctx.globalCompositeOperation = 'source-over';
      ctx.shadowColor = 'transparent';
      ctx.clearRect(0,0,width,height);
      ctx.drawImage(source,0,0,width,height);
      if (options.shade > 0 && items.some(spot)) {
        ctx.save();
        ctx.fillStyle = 'rgba(0,0,0,' + Math.min(.8, options.shade) + ')';
        ctx.fillRect(0,0,width,height);
        ctx.beginPath();
        for (const a of items) if (spot(a)) outline(ctx,a,scale);
        ctx.clip('nonzero');
        ctx.drawImage(source,0,0,width,height);
        ctx.restore();
      }
      if (privacy && !needsSource) redact(ctx,masks,mosaics,scale);
      ctx.lineCap = 'round';
      ctx.lineJoin = 'round';
      if (options.shadow) {
        ctx.shadowColor = 'rgba(0,0,0,.38)';
        ctx.shadowBlur = 3*scale;
        ctx.shadowOffsetY = 1.25*scale;
      }
      let n = 0;
      for (const a of items) {
        if (a.type === 'mask' || a.type === 'mosaic') continue;
        ctx.save();
        try {
          ctx.fillStyle = ctx.strokeStyle = color(a);
          ctx.globalAlpha = clamp(a.opacity ?? 1, 0, 1);
          ctx.lineWidth = ink(a, scale);
          mark(ctx,a,scale,source,a.type === 'badge' ? ++n : 0);
          if (options.numbered && (a.type === 'rect' || a.type === 'ellipse')) {
            const b = box(a), r = 11*scale;
            const inset = a.type === 'ellipse' ? .14645 : 0;
            // Offset along the upper edge to leave the resize handle accessible.
            const dx = b.w>7*r ? 2.4*r : (b.x>2.6*r ? -1.45*r : 1.5*r);
            badge(ctx,clamp(b.x+b.w*inset+dx, r+scale, width-r-scale),
                      clamp(b.y+b.h*inset, r+scale, height-r-scale), r, ++n, color(a), scale);
          }
        } finally { ctx.restore(); }
      }
      // Preserve opaque black in every masked pixel, even after later annotations.
      ctx.shadowColor = 'transparent';
      cover(ctx,masks);
    } finally { ctx.restore(); }
  };
})();
