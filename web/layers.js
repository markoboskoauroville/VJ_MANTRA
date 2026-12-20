/* VJ Mantra LAYERS (VJ8, 19.12.2026): things laid into the picture besides the preset. Three layers, one shape:
     image   any PNG/JPG/SVG, its alpha kept
     pattern any *.pattern.json (pattern.js, the format of VJ_MANTRA_PRIVATE/pattern/didgeridoo.pattern.json; the didgeridoo
             is the built-in one), drawn every frame, so it moves (scroll, mutation) as in VJ5
     text    a line of text (or several, one per line), sans only (rule no-serif-no-glass), colour
   Each has two ways:
     "milk" = fed into butterchurn's feedback buffer every frame (milkfeed.js, the didgeridoo's MILKDROP WAY), so the
              preset's own motion smears, spins and dissolves it; opacity = how much of it replaces the buffer each frame.
     "top"  = laid on top of the picture untouched (a 2D canvas over the stage); opacity = its opacity.
   Opacity is kept per way (milk 0.35, top 1.0 by default, strategy tab 19.12.2026: top at .35 was too faint on a bright
   picture). size = fraction of the stage height, x / y = its centre (0..1, 0,0 = top left), on = shown, edge = a thin dark
   edge around it (reads on a bright picture).
   Presets with big comp shaders hide a fed picture (VJ6 lesson); these show it: Rovastar - Oozing Resistance,
   Rovastar + Geiss - Hurricane Nightmare, Krash + Illusion - Spiral Movement.

   index.html: VJLayers.attach(viz, canvas) after createVisualizer; VJLayers.frame() right before viz.render().
   Swift (Layers.swift) / API:  vj.layers.set(kind, opts) -> state json;  vj.layers.image(url, opts, name) -> Promise;
   vj.layers.pattern(json|url, opts, name) -> Promise;  vj.layers.clear(kind);  vj.layers.state().
   Drag and drop onto the stage: a picture -> image, a *.pattern.json / *.json -> pattern, a .txt -> text. The page tells
   Swift (webkit.messageHandlers.layers, {kind, name, data}) so it is kept and comes back at the next start.
*/
(function (root) {
  'use strict';
  const SANS = '-apple-system, "SF Pro Display", "Helvetica Neue", Helvetica, Arial, sans-serif';
  const base = () => ({ on: true, way: 'milk', size: 0.6, x: 0.5, y: 0.5, op: { milk: 0.35, top: 1.0 }, edge: false, name: '' });
  const L = {
    image: Object.assign(base(), { w: 0, h: 0 }),
    pattern: Object.assign(base(), { size: 1.0, on: false }),
    text: Object.assign(base(), { size: 0.12, y: 0.85, text: '', colour: '#ffffff', weight: 700 })
  };
  const KINDS = ['pattern', 'image', 'text'];                 // drawing order (text last, on top of the others)
  let viz = null, stage = null, feeder = null, img = null, pat = null, t0 = performance.now();
  const dirty = { image: true, pattern: true, text: true };
  const src = {};                                             // per layer: the canvas fed into the buffer (buffer size)
  for (const k of KINDS) src[k] = document.createElement('canvas');
  const top = document.createElement('canvas');               // what lies on top (stage size), all layers in one
  top.style.cssText = 'position:fixed;left:0;top:0;width:100vw;height:100vh;pointer-events:none;display:block';
  const topLayer = {};                                        // per layer: its own top canvas, composed into `top`
  for (const k of KINDS) topLayer[k] = document.createElement('canvas');

  function attach(v, cv) {
    viz = v; stage = cv;
    // v14: two visualizers take turns (transitions): one feeder each, made once
    attach.feeders = attach.feeders || new Map();
    if (root.VJFeed && !attach.feeders.has(v)) attach.feeders.set(v, root.VJFeed.create(v));
    feeder = root.VJFeed ? attach.feeders.get(v) : null;
    if (!top.parentNode) document.body.appendChild(top);
    for (const k of KINDS) dirty[k] = true;
  }
  function edgeOn(ctx, o, H) {
    if (!o.edge) return;
    ctx.shadowColor = 'rgba(0,0,0,0.9)'; ctx.shadowBlur = Math.max(2, H * 0.006); ctx.shadowOffsetX = ctx.shadowOffsetY = 0;
  }
  // draws one layer as o says into a W x H canvas (cleared first)
  function paint(kind, cv, W, H) {
    const o = L[kind], ctx = cv.getContext('2d');
    if (cv.width !== W || cv.height !== H) { cv.width = W; cv.height = H; }
    ctx.save(); ctx.clearRect(0, 0, W, H);
    if (o.on) {
      if (kind === 'image' && img) {
        edgeOn(ctx, o, H);
        const h = Math.max(1, o.size * H), w = h * (img.naturalWidth || img.width) / (img.naturalHeight || img.height);
        ctx.drawImage(img, o.x * W - w / 2, o.y * H - h / 2, w, h);
        if (o.edge) { ctx.shadowColor = 'transparent'; ctx.drawImage(img, o.x * W - w / 2, o.y * H - h / 2, w, h); }
      } else if (kind === 'pattern' && pat) {
        // the pattern fills a box of size x size*W/H (size 1 = the whole stage), centred at x, y
        const bw = Math.max(2, Math.round(o.size * W)), bh = Math.max(2, Math.round(o.size * H));
        const pc = paint.pc || (paint.pc = document.createElement('canvas'));
        if (pc.width !== bw || pc.height !== bh) { pc.width = bw; pc.height = bh; }
        pat.draw(pc, o.params || {}, (performance.now() - t0) / 1000);
        edgeOn(ctx, o, H);
        ctx.drawImage(pc, o.x * W - bw / 2, o.y * H - bh / 2);
      } else if (kind === 'text' && o.text) {
        const px = Math.max(4, o.size * H), lines = String(o.text).split('\n');
        ctx.font = `${o.weight} ${px}px ${SANS}`; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
        ctx.fillStyle = o.colour;
        if (o.edge) { ctx.lineJoin = 'round'; ctx.lineWidth = Math.max(2, px * 0.08); ctx.strokeStyle = 'rgba(0,0,0,0.9)'; }
        lines.forEach((ln, i) => {
          const y = o.y * H + (i - (lines.length - 1) / 2) * px * 1.15;
          if (o.edge) ctx.strokeText(ln, o.x * W, y);
          ctx.fillText(ln, o.x * W, y);
        });
      }
    }
    ctx.restore();
  }
  function frame() {
    if (!viz) return;
    const r = viz.renderer, W = r.texsizeX, H = r.texsizeY;
    let topChanged = false;
    if (stage && (top.width !== stage.width || top.height !== stage.height)) { top.width = stage.width; top.height = stage.height; topChanged = true; }
    for (const k of KINDS) {
      const o = L[k], live = k === 'pattern' && o.on && pat;     // the pattern moves: drawn every frame
      if (o.way === 'milk') {
        if (dirty[k] || live || src[k].width !== W || src[k].height !== H) { paint(k, src[k], W, H); if (topLayer[k].width) { topLayer[k].width = 0; topChanged = true; } }
        if (feeder && o.on && !noFeed[k] && (k !== 'image' || img) && (k !== 'pattern' || pat) && (k !== 'text' || o.text)) feeder.feed(src[k], o.op.milk);
      } else if (dirty[k] || live || topChanged || topLayer[k].width !== top.width) {
        paint(k, topLayer[k], top.width, top.height); topChanged = true;
      }
      dirty[k] = false;
    }
    if (topChanged) {
      const c = top.getContext('2d');
      c.clearRect(0, 0, top.width, top.height);
      for (const k of KINDS) if (L[k].way === 'top' && L[k].on && topLayer[k].width) { c.globalAlpha = L[k].op.top; c.drawImage(topLayer[k], 0, 0); }
      c.globalAlpha = 1;
    }
  }
  // RECORDER (v8, rec.js): while recording, a fed layer that is not chosen is not fed (it would be inside the visualization)
  let noFeed = {};
  function recNoFeed(o) { noFeed = o || {}; }
  // RECORDER: the chosen layers that are not inside the visualization, drawn on ctx (W x H); true when anything was drawn.
  // A top layer as it lies on the stage; a fed layer only when the visualization is NOT recorded (then it is drawn flat).
  function recCompose(ctx, W, H, ch, vizOn) {
    ctx.clearRect(0, 0, W, H);
    let any = false;
    for (const k of KINDS) {
      const o = L[k];
      if (!ch[k] || !o.on || (k === 'image' && !img) || (k === 'pattern' && !pat) || (k === 'text' && !o.text)) continue;
      if (o.way === 'top' && topLayer[k].width) { ctx.globalAlpha = o.op.top; ctx.drawImage(topLayer[k], 0, 0, W, H); any = true; }
      else if (o.way === 'milk' && !vizOn && src[k].width) { ctx.globalAlpha = 1; ctx.drawImage(src[k], 0, 0, W, H); any = true; }
    }
    ctx.globalAlpha = 1;
    return any;
  }
  const c01 = (x, d) => { x = +x; return isFinite(x) ? Math.min(1, Math.max(0, x)) : d; };
  function set(kind, opts) {
    const o = L[kind]; if (!o) return state();
    opts = typeof opts === 'string' ? JSON.parse(opts) : (opts || {});
    if ('on' in opts) o.on = !!opts.on;
    if ('edge' in opts) o.edge = !!opts.edge;
    if (opts.way === 'milk' || opts.way === 'top') o.way = opts.way;
    for (const k of ['x', 'y']) if (k in opts) o[k] = c01(opts[k], o[k]);
    if ('opacity' in opts) o.op[o.way] = c01(opts.opacity, o.op[o.way]);      // the opacity of the way it is in now
    if (opts.op) for (const w of ['milk', 'top']) if (w in opts.op) o.op[w] = c01(opts.op[w], o.op[w]);
    if ('size' in opts) o.size = Math.min(4, Math.max(0.02, +opts.size || o.size));
    if (kind === 'text') {
      if ('text' in opts) o.text = String(opts.text);
      if (typeof opts.colour === 'string' && /^#[0-9a-f]{6}$/i.test(opts.colour)) o.colour = opts.colour;
      if ('weight' in opts) o.weight = Math.min(900, Math.max(100, Math.round((+opts.weight || 700) / 100) * 100));
    }
    if (kind === 'pattern' && opts.params && typeof opts.params === 'object') o.params = opts.params;
    if ('name' in opts) o.name = String(opts.name);
    dirty[kind] = true;
    return state();
  }
  // url: a file URL, http URL or data: URL (Swift passes a data URL for a file from anywhere on the disk)
  function image(url, opts, name) {
    return new Promise(res => {
      const im = new Image();
      im.onload = () => {
        img = im; L.image.name = name || String(url).slice(0, 80); L.image.w = im.naturalWidth; L.image.h = im.naturalHeight;
        res(set('image', opts || {}));
      };
      im.onerror = () => res(JSON.stringify({ error: 'the picture did not load' }));
      im.src = url;
    });
  }
  // json: the pattern object, its text, or a URL to fetch (default: the built-in didgeridoo)
  async function pattern(json, opts, name) {
    try {
      if (!json) json = 'didgeridoo.pattern.json';
      if (typeof json === 'string' && !/^\s*\{/.test(json)) { name = name || json.split('/').pop(); json = await (await fetch(json)).json(); }
      else if (typeof json === 'string') json = JSON.parse(json);
      pat = root.VJPattern.create(json);
      L.pattern.name = name || json.name || 'pattern';
      return set('pattern', Object.assign({ on: true }, opts || {}));
    } catch (e) { return JSON.stringify({ error: 'the pattern did not load: ' + e.message }); }
  }
  function clear(kind) {
    if (kind === 'image') { img = null; L.image.w = L.image.h = 0; L.image.name = ''; }
    if (kind === 'pattern') { pat = null; L.pattern.name = ''; }
    if (kind === 'text') L.text.text = '';
    dirty[kind] = true;
    return state();
  }
  function state() {
    return JSON.stringify({ image: Object.assign({ loaded: !!img }, L.image), pattern: Object.assign({ loaded: !!pat }, L.pattern, { params: undefined }), text: L.text });
  }

  // drag and drop onto the stage (the web view would otherwise open the file in place of the stage)
  function tell(kind, name, data) {
    const h = root.webkit && root.webkit.messageHandlers && root.webkit.messageHandlers.layers;
    if (h) h.postMessage({ kind, name, data });
  }
  addEventListener('dragover', e => { e.preventDefault(); if (e.dataTransfer) e.dataTransfer.dropEffect = 'copy'; });
  addEventListener('drop', e => {
    e.preventDefault();
    const f = e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files[0]; if (!f) return;
    const rd = new FileReader(), n = f.name.toLowerCase();
    if (/\.(png|jpe?g|gif|webp|svg)$/.test(n) || /^image\//.test(f.type)) {
      rd.onload = () => image(rd.result, { on: true }, f.name).then(() => tell('image', f.name, rd.result)); rd.readAsDataURL(f);
    } else if (/\.json$/.test(n)) {
      rd.onload = () => pattern(rd.result, { on: true }, f.name).then(s => { if (!/error/.test(s)) tell('pattern', f.name, rd.result); }); rd.readAsText(f);
    } else if (/\.txt$/.test(n) || /^text\//.test(f.type)) {
      rd.onload = () => { set('text', { text: String(rd.result).trim(), on: true }); tell('text', f.name, String(rd.result).trim()); }; rd.readAsText(f);
    }
  });

  root.VJLayers = { attach, frame, set, image, pattern, clear, state, recCompose, recNoFeed };
})(window);
