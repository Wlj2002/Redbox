// Local UI borders on a frozen screenshot. No reads from the display after capture.
window.redboxEdges = function redboxEdges(image, scale) {
  const sw = image.naturalWidth, sh = image.naturalHeight;
  const step = Math.max(1, Number(scale) || 1, sw / 2600, sh / 2000);
  const w = Math.round(sw / step), h = Math.round(sh / step);
  if (!(w >= 15 && h >= 11)) return () => [];
  const canvas = document.createElement('canvas');
  canvas.width = w; canvas.height = h;
  const ctx = canvas.getContext('2d', {willReadFrequently:true});
  ctx.drawImage(image, 0, 0, w, h);
  let pixels = ctx.getImageData(0, 0, w, h).data;
  canvas.width = canvas.height = 1;

  // A border is a sustained change of colour across a straight line. Checking
  // both sides rejects individual glyphs and most texture in photos.
  function segments(across, along, stride, advance, minRun) {
    const out = [];
    for (let pos = 1; pos < across; pos++) {
      let start = 0, i = pos * stride;
      while (start <= along - minRun) {
        const j = i - stride;
        const r = pixels[i], g = pixels[i+1], b = pixels[i+2];
        const dr = r - pixels[j], dg = g - pixels[j+1], db = b - pixels[j+2];
        const strength = Math.max(Math.abs(dr), Math.abs(dg), Math.abs(db));
        if (strength < 5) { start++; i += advance; continue; }
        const tol = strength < 12 ? 2 : 5;
        let end = start + 1;
        i += advance;
        while (end < along && Math.abs(pixels[i] - r) <= tol &&
            Math.abs(pixels[i+1] - g) <= tol && Math.abs(pixels[i+2] - b) <= tol &&
            Math.abs(pixels[i-stride] - pixels[j]) <= tol &&
            Math.abs(pixels[i-stride+1] - pixels[j+1]) <= tol &&
            Math.abs(pixels[i-stride+2] - pixels[j+2]) <= tol) {
          i += advance; end++;
        }
        if (end - start >= minRun) out.push({pos, start, end, strength});
        start = end;
      }
    }
    return out;
  }
  const rows = segments(h, w, w*4, 4, 12), cols = segments(w, h, 4, w*4, 7);
  pixels = null;

  function sides(lines, p, q) {
    const before = [], after = [];
    for (const line of lines) {
      const length = line.end - line.start;
      const margin = Math.min(18, length + 1);
      if (q < line.start - margin || q > line.end + margin) continue;
      const list = line.pos <= p ? before : after;
      const prev = list[list.length-1];
      // Collapse adjacent edges of a thin outline or anti-aliased stroke.
      if (prev && line.pos - prev.pos <= 2) {
        if (length > prev.end-prev.start+2 || (length >= prev.end-prev.start-2 &&
             (line.strength > prev.strength || (line.strength === prev.strength && list === after)))) {
          list[list.length-1] = line;
        }
      } else list.push(line);
    }
    // Bound the pairing work for very dense grids, but retain long enclosing
    // edges even when a line of text contributes dozens of short stems.
    function limit(list) {
      if (list.length <= 32) return list;
      const outer = list.slice(14).sort((a,b) => (b.end-b.start)-(a.end-a.start)).slice(0,18);
      return list.slice(0,14).concat(outer.sort((a,b)=>Math.abs(a.pos-p)-Math.abs(b.pos-p)));
    }
    return [limit(before.reverse()), limit(after)];
  }
  function fits(edge, lo, hi, radius) {
    return edge.start >= lo - 3 && edge.start <= lo + radius &&
           edge.end <= hi + 3 && edge.end >= hi - radius;
  }
  function lookup(x, y) {
    if (!(x >= 0 && y >= 0 && x < sw && y < sh)) return [];
    x *= w / sw; y *= h / sh;
    const [up, down] = sides(rows, y, x), [left, right] = sides(cols, x, y);
    const boxes = [];
    function add(l,t,r,b,error = 0) {
      if ((r-l)*(b-t) > w*h*.94) return;
      const i = boxes.findIndex(a => Math.abs(a[0]-l) <= 7 && Math.abs(a[1]-t) <= 7 &&
        Math.abs(a[2]-r) <= 7 && Math.abs(a[3]-b) <= 7);
      if (i < 0) boxes.push([l,t,r,b,error]);
      else if (boxes[i][4] > error) boxes[i] = [l,t,r,b,error];
    }
    for (const u of up) for (const d of down) {
      const t = u.pos, b = d.pos, height = b-t;
      if (height < 11 || Math.abs(u.start-d.start)>18 || Math.abs(u.end-d.end)>18) continue;
      for (const a of left) {
        const l = a.pos;
        if (l > u.start+3 || l < u.start-20 || !fits(a,t,b,20)) continue;
        for (const c of right) {
          const r = c.pos, width = r-l, radius = Math.min(20, Math.min(width,height)/2+2);
          if (width < 15 || width*height < 240 || !fits(c,t,b,radius) ||
              !fits(a,t,b,radius) || !fits(u,l,r,radius) || !fits(d,l,r,radius)) continue;
          // At a rounded corner the horizontal and vertical tangents terminate
          // about the same distance from the corner. Never pair nearby buttons.
          const ul = Math.abs((u.start-l)-(a.start-t)), ur = Math.abs((r-u.end)-(c.start-t));
          const dl = Math.abs((d.start-l)-(b-a.end)), dr = Math.abs((r-d.end)-(b-c.end));
          if (Math.max(ul,ur,dl,dr) <= 5) add(l,t,r,b,ul+ur+dl+dr);
        }
      }
    }
    // Lists often use only horizontal separators. Only the nearest matching
    // pair is a row; combining arbitrary dividers makes phantom groups.
    const u = up.find(a => a.end-a.start >= 76), d = down.find(a => a.end-a.start >= 76);
    if (u && d && Math.abs(u.start-d.start)<=3 && Math.abs(u.end-d.end)<=3) {
      const l = Math.min(u.start,d.start), r = Math.max(u.end,d.end);
      const height = d.pos-u.pos;
      if (x >= l && x < r && height >= 15 && height <= Math.min(140,(r-l)*.8) &&
          !boxes.some(a => Math.abs(a[1]-u.pos)<=3 && Math.abs(a[3]-d.pos)<=3)) add(l,u.pos,r,d.pos);
    }
    const area = a => (a[2]-a[0])*(a[3]-a[1]);
    return boxes.sort((a,b) => area(a)-area(b)).slice(0,6).map(([l,t,r,b]) => {
      const X = Math.round(l*sw/w), Y = Math.round(t*sh/h);
      return [X,Y,Math.round(r*sw/w)-X,Math.round(b*sh/h)-Y,'edge'];
    });
  }
  return lookup;
};
