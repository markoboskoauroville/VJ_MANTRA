/* VJ Mantra LAYERS (VJ8, 19.12.2026): things laid into the picture besides the preset.
   Step 1 (this file now): the CUSTOM IMAGE, any PNG/JPG/SVG with its alpha kept, two ways:
     way "milk" = fed into butterchurn's feedback buffer every frame (milkfeed.js, the didgeridoo's MILKDROP WAY), so the
                  preset's own motion smears, spins and dissolves it; opacity = how much of it replaces the buffer each frame.
     way "top"  = laid on top of the picture untouched (a 2D canvas over the stage), opacity = its opacity.
   size = fraction of the stage height, x / y = its centre (0..1, 0,0 = top left), on = shown or not.
   Presets with big comp shaders hide a fed picture (VJ6 lesson); these show it: Rovastar - Oozing Resistance,
   Rovastar + Geiss - Hurricane Nightmare, Krash + Illusion - Spiral Movement.
   Steps 2 and 3 (custom pattern, text) come into this same file.

   index.html: VJLayers.attach(viz, canvas) after createVisualizer; VJLayers.frame() right before viz.render().
   Swift / API: vj.layers.image(url, opts) -> Promise of the state json; vj.layers.set("image", opts); vj.layers.state().
*/
(function (root) {
  'use strict';
  const L = {
    image: { on: true, way: 'milk', size: 0.6, x: 0.5, y: 0.5, opacity: 0.35, name: '', w: 0, h: 0 }
  };
  let viz = null, stage = null, feeder = null, img = null, dirty = true;
  const feedCv = document.createElement('canvas');            // what is fed (buffer size)
  const top = document.createElement('canvas');               // what lies on top (stage size)
  top.style.cssText = 'position:fixed;left:0;top:0;width:100vw;height:100vh;pointer-events:none;display:block';

  function attach(v, cv) {
    viz = v; stage = cv;
    feeder = root.VJFeed ? root.VJFeed.create(v) : null;
    if (!top.parentNode) document.body.appendChild(top);
    dirty = true;
  }
  function place(ctx, W, H, o) {                              // draws the image as o says into a W x H canvas
    ctx.clearRect(0, 0, W, H);
    if (!img || !o.on) return;
    const h = Math.max(1, o.size * H), w = h * (img.naturalWidth || img.width) / (img.naturalHeight || img.height);
    ctx.drawImage(img, o.x * W - w / 2, o.y * H - h / 2, w, h);
  }
  function redraw() {
    const o = L.image, r = viz && viz.renderer;
    if (r && (feedCv.width !== r.texsizeX || feedCv.height !== r.texsizeY)) { feedCv.width = r.texsizeX; feedCv.height = r.texsizeY; }
    if (stage && (top.width !== stage.width || top.height !== stage.height)) { top.width = stage.width; top.height = stage.height; }
    const fc = feedCv.getContext('2d'), tc = top.getContext('2d');
    if (o.way === 'milk') { place(fc, feedCv.width, feedCv.height, o); tc.clearRect(0, 0, top.width, top.height); }
    else { fc.clearRect(0, 0, feedCv.width, feedCv.height); place(tc, top.width, top.height, o); }
    top.style.opacity = o.way === 'top' ? String(o.opacity) : '1';
    dirty = false;
  }
  // every frame, right before viz.render()
  function frame() {
    if (!viz) return;
    const r = viz.renderer;
    if (dirty || feedCv.width !== r.texsizeX || feedCv.height !== r.texsizeY || (stage && top.width !== stage.width)) redraw();
    const o = L.image;
    if (feeder && img && o.on && o.way === 'milk') feeder.feed(feedCv, o.opacity);
  }
  function clamp01(x, d) { x = +x; return isFinite(x) ? Math.min(1, Math.max(0, x)) : d; }
  function set(kind, opts) {
    const o = L[kind]; if (!o) return state();
    opts = typeof opts === 'string' ? JSON.parse(opts) : (opts || {});
    if ('on' in opts) o.on = !!opts.on;
    if (opts.way === 'milk' || opts.way === 'top') o.way = opts.way;
    for (const k of ['x', 'y', 'opacity']) if (k in opts) o[k] = clamp01(opts[k], o[k]);
    if ('size' in opts) o.size = Math.min(4, Math.max(0.02, +opts.size || o.size));
    dirty = true;
    return state();
  }
  // url: a file URL, http URL or data: URL (Swift passes a data URL for a file from anywhere on the disk)
  function image(url, opts, name) {
    return new Promise(res => {
      const im = new Image();
      im.onload = () => {
        img = im; L.image.name = name || String(url).slice(0, 80); L.image.w = im.naturalWidth; L.image.h = im.naturalHeight;
        set('image', opts || {}); res(state());
      };
      im.onerror = () => res(JSON.stringify({ error: 'the picture did not load' }));
      im.src = url;
    });
  }
  function clearImage() { img = null; L.image.name = ''; L.image.w = L.image.h = 0; dirty = true; return state(); }
  function state() { return JSON.stringify(Object.assign({ hasImage: !!img }, { image: L.image })); }

  root.VJLayers = { attach, frame, set, image, clearImage, state };
})(window);
