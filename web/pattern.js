/* VJ Mantra pattern engine (VJ5, 19.12.2026). Draws an instrument's painted pattern from its *.pattern.json
   (measured from the clip by tools/scan.py, never a pasted photograph). Canvas 2D only, so the app's WKWebView can load it
   beside butterchurn. No Math.random: every picture is a function of (params, seed, t), so a take can be repeated.

   const P = VJPattern.create(json);  P.draw(canvas, params, t);  // params: see VJPattern.PARAMS (ids of e16_pages.json)
   Values are 0..1 like an E16 ring, except pat_mutation (0..1 = 16 steps of the seeded walk) and pat_seed (integer 1..16,
   no knob of its own: the PUSH of MUT steps it to the NEXT seed, 1..16 then 1, shown on the OLED, written in the take log).
   Every knob has an on flag (PUSH): params.on[id] === false switches that component off (the pattern broken into parts).

   VJ6, the sound: P.draw(canvas, params, t, snd), snd = one frame of tools/sound.py ({bass, mid, treb, bass_att, mid_att,
   treb_att, pos, beat}; beat = how many beats have passed). Without snd the picture is the silent one, as in VJ5.
   Two ways, both his: BEAT CUT (CUT on: every 1/2/4/8 beats a hard cut to another variation from a pool) is drawn here;
   the MILKDROP WAY (FEED pushed on) is milkfeed.js: this picture painted into butterchurn's feedback buffer every frame.
*/
(function (root) {
  'use strict';

  // id, OLED name, default, what "off" means. Pages 16 and 17 of e16_pages.json.
  const PARAMS = [
    // page 16 PATTERN A
    ['pat_bands', 'BAND', 0.42, 'default'],        // how much tube is across the screen: 2 .. 20 diameters
    ['pat_width_spread', 'WIDE', 0.5, 'default'],  // 0 equal widths, .5 measured, 1 exaggerated
    ['pat_order', 'ORDR', 0.0, 'default'],         // 0 scanned order .. 1 fully shuffled (seeded)
    ['pat_red', 'RED', 0.5, 'hide'],               // amount of each paint: .5 measured, 0 none, 1 double
    ['pat_ochre', 'OCHR', 0.5, 'hide'],
    ['pat_black', 'BLK', 0.5, 'hide'],
    ['pat_white_line', 'LINE', 0.33, 'hide'],      // white line width: .33 measured, 1 = 3x
    ['pat_curve', 'CURV', 0.5, 'hide'],            // cylinder shading
    ['pat_shine', 'SHIN', 0.3, 'hide'],            // the soft highlight along the tube
    ['pat_scroll', 'SCRL', 0.5, 'default'],        // scroll speed along the tube, .5 = still
    ['pat_rotate', 'ROT', 0.5, 'default'],         // -180 .. 180 degrees, .5 = 0
    ['pat_tilt', 'TILT', 0.5, 'default'],          // band slant (the clip's view from the side), .5 = straight
    ['pat_leaf_size', 'LEAF', 0.5, 'hide'],        // vine size: .5 measured
    ['pat_leaf_count', 'LFN', 0.17, 'hide'],       // vines around the tube: round(v * 6), measured 1
    ['pat_mutation', 'MUT', 0.0, 'default'],       // the seeded walk, 0..1 = steps 0..16, smooth between steps
    // page 17 PATTERN B
    ['pat_kaleido', 'KALS', 0.0, 'hide'],          // 0 off, else 2 .. 16 wedges
    ['pat_mirror', 'MIRR', 0.0, 'hide'],           // 0 none, .25 left-right, .5 top-bottom, .75+ both
    ['pat_tile', 'TILE', 0.0, 'hide'],             // 1 .. 6 tiles across
    ['pat_zoom', 'ZOOM', 0.5, 'default'],          // 0.25x .. 4x, .5 = 1x
    ['pat_glow', 'GLOW', 0.25, 'hide'],
    ['pat_transparency', 'TRNS', 0.0, 'default'],  // the black paint becomes see-through first, then the rest
    ['pat_beat_cut', 'CUT', 0.0, 'default'],       // switch: >= .5 = BEAT CUT on
    ['pat_cut_div', 'CDIV', 0.0, 'default'],       // cut every 1 / 2 / 4 / 8 beats (four quarters of the ring)
    ['pat_pool', 'POOL', 0.5, 'default'],          // how many variations the cuts choose from: 2 .. 16
    ['pat_snd_scroll', 'S>SC', 0.0, 'default'],    // the sound pushes the bands along the tube
    ['pat_snd_width', 'S>WD', 0.0, 'default'],     // the bass breathes the band widths (neighbours in opposite phase)
    ['pat_snd_glow', 'S>GL', 0.0, 'default'],      // the treble and mids light the glow
    ['pat_feed', 'FEED', 0.3, 'default'],          // MILKDROP WAY (milkfeed.js): TURN = how much pattern goes into the buffer per frame, PUSH = the way on/off
    ['pat_feed_amount', 'FAMT', 0.5, 'default'],   // how much the bass drives that feed (0 = steady, 1 = only on the bass)
    ['pat_warmth', 'WARM', 1.0, 'default'],        // page 17 knob 15. 1 = the colours as the eye sees the clip (warm bulbs), 0 = white-balanced
    ['pat_seed', 'SEED', 1, 'default'],            // integer 1..16, no knob: the PUSH of MUT steps it
  ];
  const DEF = Object.fromEntries(PARAMS.map(p => [p[0], p[2]]));
  const OFF = Object.fromEntries(PARAMS.map(p => [p[0], p[3]]));
  const SHORT = Object.fromEntries(PARAMS.map(p => [p[1].toLowerCase().replace('>', ''), p[0]]));

  // ---------- seeded randomness ----------
  function hash(a, b) { let h = 2166136261 ^ a; h = Math.imul(h ^ b, 16777619); h ^= h >>> 13; h = Math.imul(h, 0x5bd1e995); return (h ^ (h >>> 15)) >>> 0; }
  function rng(seed, k) { let s = hash(seed | 0, k | 0) || 1; return () => { s |= 0; s = s + 0x6D2B79F5 | 0; let t = Math.imul(s ^ s >>> 15, 1 | s); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296; }; }
  const lerp = (a, b, t) => a + (b - a) * t;
  const clamp01 = x => Math.max(0, Math.min(1, x));

  function create(json) {
    const CW = json.colours_warm || json.colours, CN = json.colours_neutral || json.colours;
    let colours = CW, warmthNow = 1;
    function setWarmth(w) {
      if (w === warmthNow) return;
      warmthNow = w; walkCache.clear();
      colours = Object.fromEntries(Object.keys(CW).map(k => [k, CW[k].map((c, i) => lerp(CN[k][i], c, w))]));
    }
    const FACE = 1.0;   // the tube as the eye sees it: one face = one diameter; shading, shine and vines repeat per face
    const base = json.tube.map(b => ({ paint: b.paint, w: b.width, motif: b.motif || null, part: b.part }));
    const lineW = json.white_line.width_diam;               // in tube diameters
    const vineLine = json.white_line.vine_outline_frac_of_diam;
    const vine = json.vine.shapes.map(s => s.points);
    const walkCache = new Map();

    // ---------- the mutation walk: state k = small seeded step from state k-1 (neighbours stay alike) ----------
    function walkState(seed, k) {
      const key = seed + ':' + k;
      if (walkCache.has(key)) return walkCache.get(key);
      let st;
      if (k === 0) {
        st = { slots: base.map(b => ({ paint: b.paint, w: b.w, motif: b.motif, part: b.part, rgb: colours[b.paint].slice() })), vu: 0, va: 0, vflip: 1 };
      } else {
        const prev = walkState(seed, k - 1), r = rng(seed, 1000 + k);
        st = { slots: prev.slots.map(s => Object.assign({}, s, { rgb: s.rgb.slice() })), vu: prev.vu, va: prev.va, vflip: prev.vflip };
        const S = st.slots;
        // widths breathe
        S.forEach(s => { if (!s.motif) s.w = Math.max(0.12, s.w * (1 + (r() - 0.5) * 0.5)); });
        // two neighbouring bands trade places (never the vine stretch)
        for (let n = 0; n < 2; n++) {
          const i = 1 + Math.floor(r() * (S.length - 3));
          if (!S[i].motif && !S[i + 1].motif) { const t = S[i]; S[i] = S[i + 1]; S[i + 1] = t; }
        }
        // two bands trade colours (the balance of the paints stays the clip's)
        if (r() < 0.6) {
          const i = Math.floor(r() * S.length), j = Math.floor(r() * S.length);
          if (!S[i].motif && !S[j].motif) { [S[i].paint, S[j].paint] = [S[j].paint, S[i].paint]; [S[i].rgb, S[j].rgb] = [S[j].rgb, S[i].rgb]; }
        }
        // the vine moves along its stretch and around the tube, sometimes turns over
        st.vu = Math.max(-0.3, Math.min(0.3, st.vu + (r() - 0.5) * 0.2));
        st.va += (r() - 0.5) * 0.12;
        if (r() < 0.15) st.vflip *= -1;
      }
      walkCache.set(key, st);
      return st;
    }
    function mutated(seed, m) {          // m = 0..16, smooth between neighbouring steps
      const k = Math.floor(m), f = m - k;
      const a = walkState(seed, k);
      if (f < 1e-6) return a;
      const b = walkState(seed, k + 1);
      return {
        slots: a.slots.map((s, i) => {
          const o = b.slots[i];
          return { paint: f < 0.5 ? s.paint : o.paint, motif: s.motif, part: s.part, w: lerp(s.w, o.w, f), rgb: s.rgb.map((c, j) => lerp(c, o.rgb[j], f)) };
        }),
        vu: lerp(a.vu, b.vu, f), va: lerp(a.va, b.va, f), vflip: f < 0.5 ? a.vflip : b.vflip,
      };
    }

    // ---------- the band layout for the current knobs ----------
    // beat cut: slot = which cut we are in; the variation of a slot is seeded and never the same as the slot before
    const cutCache = new Map();
    function cutVariation(seed, slot, pool) {
      const key = seed + ':' + pool;
      let arr = cutCache.get(key);
      if (!arr) { arr = []; cutCache.set(key, arr); }
      for (let j = arr.length; j <= slot; j++) {
        if (j === 0) { arr.push(0); continue; }
        arr.push((arr[j - 1] + 1 + hash(seed, 5000 + j) % (pool - 1)) % pool);
      }
      return arr[slot];
    }
    function cutStep(p, snd) {
      if (!snd || snd.beat == null || p.on.pat_beat_cut === false || p.pat_beat_cut < 0.5) return 0;
      const div = [1, 2, 4, 8][Math.min(3, Math.floor(p.pat_cut_div * 4))];
      const pool = p.on.pat_pool === false ? 8 : 2 + Math.round(p.pat_pool * 14);
      const v = cutVariation(p.pat_seed, Math.floor(snd.beat / div), pool);
      return v * 3;   // three walk steps apart: a cut must be seen, the pattern stays the same pattern
    }
    // beat cut may also change the part shown (params.cut_parts, e.g. ['all','bell','vine','mouth']): seeded per cut,
    // never the same part twice in a row
    function cutPart(p, snd) {
      if (!p.cut_parts || !p.cut_parts.length || !snd || snd.beat == null || p.on.pat_beat_cut === false || p.pat_beat_cut < 0.5) return p.part;
      const div = [1, 2, 4, 8][Math.min(3, Math.floor(p.pat_cut_div * 4))];
      const n = p.cut_parts.length;
      return n < 2 ? p.cut_parts[0] : p.cut_parts[cutVariation(p.pat_seed + 101, Math.floor(snd.beat / div), n)];
    }

    function layout(p, snd) {
      setWarmth(p.on.pat_warmth === false ? 1 : p.pat_warmth);
      const st = mutated(p.pat_seed, p.pat_mutation * 16 + cutStep(p, snd));
      let S = st.slots.map(s => Object.assign({}, s));
      const part = cutPart(p, snd);
      if (part && part !== 'all') S = S.filter(s => s.part === part);
      // order shuffle: a seeded list of swaps, the knob says how many are applied
      const r = rng(p.pat_seed, 77), swaps = [];
      for (let i = 0; i < S.length * 2; i++) swaps.push([Math.floor(r() * S.length), Math.floor(r() * S.length)]);
      const nsw = Math.round(p.pat_order * swaps.length);
      for (let i = 0; i < nsw; i++) { const [x, y] = swaps[i]; const t = S[x]; S[x] = S[y]; S[y] = t; }
      // width spread around the mean; colour amounts scale the widths of that paint
      const mean = S.reduce((a, s) => a + (s.motif ? 0 : s.w), 0) / Math.max(1, S.filter(s => !s.motif).length);
      const spread = p.pat_width_spread * 2;   // 0 equal, 1 measured, 2 double the difference
      const amount = { red: p.pat_red * 2, ochre: p.pat_ochre * 2, black: p.pat_black * 2 };
      const on = p.on;
      S.forEach(s => {
        if (!s.motif) s.w = Math.max(0.02, mean + (s.w - mean) * spread);
        const a = on['pat_' + (s.paint === 'ochre' ? 'ochre' : s.paint)] === false ? 0 : amount[s.paint];
        if (!s.motif) s.w *= a;
        s.hidden = (on['pat_' + s.paint] === false);
      });
      // S>WD: the bass breathes the widths, neighbouring bands in opposite phase (one grows, the next gives way)
      if (snd && on.pat_snd_width !== false && p.pat_snd_width > 0) {
        const b = Math.max(-0.8, Math.min(1.5, (snd.bass_att == null ? snd.bass : (snd.bass + snd.bass_att) / 2) - 1));
        S.forEach((s, i) => { if (!s.motif) s.w *= Math.max(0.2, 1 + p.pat_snd_width * 0.7 * b * (i % 2 ? -1 : 1)); });
      }
      S = S.filter(s => s.w > 0.005);
      let x = 0; S.forEach(s => { s.x = x; x += s.w; });
      return { S, len: x, vu: st.vu, va: st.va, vflip: st.vflip };
    }

    // ---------- the flat pattern, in tube units: x along the tube (diameters), y around it (diameters, circumference = PI) ----------
    function drawTube(ctx, p, L, x0, x1, y0, y1) {
      const on = p.on;
      const trns = p.pat_transparency;
      const alpha = paint => paint === 'black' ? 1 - trns : 1 - trns * 0.6;
      const startRep = Math.floor(x0 / L.len) - 1, endRep = Math.ceil(x1 / L.len) + 1;
      for (let rep = startRep; rep <= endRep; rep++) {
        const off = rep * L.len;
        for (const s of L.S) {
          const a = s.x + off, b = a + s.w;
          if (b < x0 || a > x1 || s.hidden) continue;
          ctx.globalAlpha = alpha(s.paint);
          ctx.fillStyle = rgb(s.rgb);
          ctx.fillRect(a, y0, s.w + 0.002, y1 - y0);
          if (s.motif === 'vine' && on.pat_leaf_size !== false && on.pat_leaf_count !== false) drawVines(ctx, p, L, a, s.w, y0, y1);
        }
        // white lines at every boundary
        if (on.pat_white_line !== false) {
          const lw = lineW * p.pat_white_line * 3;
          ctx.globalAlpha = 1 - trns * 0.2;
          ctx.fillStyle = rgb(colours.white);
          for (const s of L.S) {
            const a = s.x + off;
            if (a < x0 - 1 || a > x1 + 1) continue;
            ctx.fillRect(a - lw / 2, y0, lw, y1 - y0);
          }
        }
      }
      ctx.globalAlpha = 1;
      // cylinder shading and shine repeat every circumference
      const k0 = Math.floor(y0 / FACE) - 1, k1 = Math.ceil(y1 / FACE) + 1;
      for (let k = k0; k <= k1; k++) {
        const top = k * FACE, circ = FACE;
        if (on.pat_curve !== false && p.pat_curve > 0) {
          const g = ctx.createLinearGradient(0, top, 0, top + circ);
          const d = p.pat_curve * 0.85;
          g.addColorStop(0, `rgba(0,0,0,${d})`); g.addColorStop(0.5, 'rgba(0,0,0,0)'); g.addColorStop(1, `rgba(0,0,0,${d})`);
          ctx.fillStyle = g; ctx.fillRect(x0, top, x1 - x0, circ);
        }
        if (on.pat_shine !== false && p.pat_shine > 0) {
          const c = top + circ * 0.36, h = circ * 0.09;
          const g = ctx.createLinearGradient(0, c - h, 0, c + h);
          g.addColorStop(0, 'rgba(255,240,225,0)'); g.addColorStop(0.5, `rgba(255,240,225,${p.pat_shine * 0.5})`); g.addColorStop(1, 'rgba(255,240,225,0)');
          ctx.fillStyle = g; ctx.fillRect(x0, c - h, x1 - x0, 2 * h);
        }
      }
    }

    function drawVines(ctx, p, L, a, w, y0, y1) {
      const n = Math.max(1, Math.round(p.pat_leaf_count * 6)), size = p.pat_leaf_size * 2;
      const trns = p.pat_transparency;
      ctx.save();
      ctx.beginPath(); ctx.rect(a, y0, w, y1 - y0); ctx.clip();
      const k0 = Math.floor(y0 / FACE) - 1, k1 = Math.ceil(y1 / FACE) + 1;
      for (let k = k0; k <= k1; k++) for (let j = 0; j < n; j++) {
        const cy = k * FACE + FACE / 2 + (j / n) * FACE + L.va * FACE;
        const flip = (j % 2 ? -1 : 1) * L.vflip;
        const path = new Path2D();
        for (const pts of vine) {
          pts.forEach(([u, ar], i) => {
            const x = a + w / 2 + ((u - 0.5) * w + L.vu * w) * size * flip / Math.sqrt(n);
            const y = cy + ar * size / Math.sqrt(n);   // more vines per face = smaller vines
            i ? path.lineTo(x, y) : path.moveTo(x, y);
          });
          path.closePath();
        }
        ctx.lineJoin = 'round';
        ctx.globalAlpha = 1 - trns * 0.2;
        ctx.strokeStyle = rgb(colours.white); ctx.lineWidth = vineLine * 2 * size * (p.pat_white_line * 3);
        if (p.on.pat_white_line !== false) ctx.stroke(path);
        ctx.globalAlpha = 1 - trns;
        ctx.fillStyle = rgb(colours.black); ctx.fill(path);
      }
      ctx.restore();
    }

    // ---------- composition: zoom, rotate, tilt, tile, mirror, kaleidoscope, glow ----------
    let off1 = null, off2 = null, small = null;
    function canvasOf(c, W, H) { if (!c) c = (typeof OffscreenCanvas !== 'undefined') ? new OffscreenCanvas(W, H) : document.createElement('canvas'); if (c.width !== W || c.height !== H) { c.width = W; c.height = H; } return c; }

    function draw(canvas, params, t, snd) {
      const p = Object.assign({}, DEF, params || {});
      p.on = Object.assign({}, (params && params.on) || {});
      t = t || 0;
      const W = canvas.width, H = canvas.height, ctx = canvas.getContext('2d');
      const L = layout(p, snd);
      const on = p.on;
      // tiles: the picture is drawn into one cell, then copied
      const tiles = on.pat_tile === false ? 1 : 1 + Math.round(p.pat_tile * 5);
      const cw = Math.ceil(W / tiles), ch = Math.ceil(H / tiles);
      off1 = canvasOf(off1, cw, ch);
      const c1 = off1.getContext('2d');
      c1.setTransform(1, 0, 0, 1, 0, 0);
      c1.fillStyle = '#000'; c1.fillRect(0, 0, cw, ch);
      const span = 2 + p.pat_bands * 18;                         // diameters across the cell
      const zoom = Math.pow(4, (p.pat_zoom - 0.5) * 2);
      const ppd = cw / span * zoom;                              // pixels per diameter
      const rot = (p.pat_rotate - 0.5) * 2 * Math.PI;
      const tilt = (p.pat_tilt - 0.5) * 1.6;
      let scroll = (p.pat_scroll - 0.5) * 2 * 3 * t;             // diameters
      if (snd && snd.pos != null && on.pat_snd_scroll !== false) scroll += p.pat_snd_scroll * 2 * snd.pos;   // S>SC
      c1.translate(cw / 2, ch / 2); c1.rotate(rot); c1.transform(1, 0, tilt, 1, 0, 0); c1.scale(ppd, ppd);
      c1.translate(-L.len / 2 - scroll, 0);
      const R = Math.hypot(cw, ch) / ppd * (1 + Math.abs(tilt));
      drawTube(c1, p, L, scroll + L.len / 2 - R, scroll + L.len / 2 + R, -R, R);
      c1.setTransform(1, 0, 0, 1, 0, 0);

      // mirror inside the cell
      const mir = on.pat_mirror === false ? 0 : p.pat_mirror;
      if (mir >= 0.125) {
        off2 = canvasOf(off2, cw, ch);
        const c2 = off2.getContext('2d'); c2.setTransform(1, 0, 0, 1, 0, 0); c2.clearRect(0, 0, cw, ch); c2.drawImage(off1, 0, 0);
        const lr = mir < 0.375 || mir >= 0.625, tb = mir >= 0.375;
        if (lr) { c1.save(); c1.beginPath(); c1.rect(cw / 2, 0, cw / 2, ch); c1.clip(); c1.translate(cw, 0); c1.scale(-1, 1); c1.drawImage(off2, 0, 0); c1.restore(); }
        if (tb) { c2.clearRect(0, 0, cw, ch); c2.drawImage(off1, 0, 0); c1.save(); c1.beginPath(); c1.rect(0, ch / 2, cw, ch / 2); c1.clip(); c1.translate(0, ch); c1.scale(1, -1); c1.drawImage(off2, 0, 0); c1.restore(); }
      }

      // kaleidoscope: a wedge of the cell, turned and mirrored around the centre
      const kal = on.pat_kaleido === false || p.pat_kaleido < 0.02 ? 0 : 2 + Math.round(p.pat_kaleido * 14);
      if (kal) {
        off2 = canvasOf(off2, cw, ch);
        const c2 = off2.getContext('2d'); c2.setTransform(1, 0, 0, 1, 0, 0); c2.clearRect(0, 0, cw, ch); c2.drawImage(off1, 0, 0);
        c1.fillStyle = '#000'; c1.fillRect(0, 0, cw, ch);
        const wedge = 2 * Math.PI / kal, rr = Math.hypot(cw, ch);
        for (let i = 0; i < kal; i++) {
          c1.save(); c1.translate(cw / 2, ch / 2); c1.rotate(i * wedge);
          if (i % 2) c1.scale(1, -1);
          c1.beginPath(); c1.moveTo(0, 0); c1.arc(0, 0, rr, -wedge / 2 - 0.004, wedge / 2 + 0.004); c1.closePath(); c1.clip();
          c1.drawImage(off2, -cw / 2, -ch / 2);
          c1.restore();
        }
      }

      // to the stage, tiled
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.globalCompositeOperation = 'source-over'; ctx.globalAlpha = 1;
      ctx.fillStyle = '#000'; ctx.fillRect(0, 0, W, H);
      for (let ty = 0; ty < tiles; ty++) for (let tx = 0; tx < tiles; tx++) ctx.drawImage(off1, tx * cw, ty * ch);

      // glow: a small copy blown up and added (no ctx.filter, so it works in every web view)
      let glow = on.pat_glow === false ? 0 : p.pat_glow;
      if (snd && on.pat_snd_glow !== false && p.pat_snd_glow > 0)   // S>GL
        glow = Math.min(1.2, glow + p.pat_snd_glow * 0.8 * Math.max(0, ((snd.treb + snd.mid) / 2) - 0.7));
      if (glow > 0) {
        small = canvasOf(small, Math.max(1, W >> 4), Math.max(1, H >> 4));
        const cs = small.getContext('2d'); cs.imageSmoothingEnabled = true; cs.imageSmoothingQuality = 'high';
        cs.drawImage(canvas, 0, 0, small.width, small.height);
        ctx.imageSmoothingEnabled = true; ctx.imageSmoothingQuality = 'high';
        ctx.globalCompositeOperation = 'lighter'; ctx.globalAlpha = glow * 0.9;
        ctx.drawImage(small, 0, 0, W, H);
        ctx.globalAlpha = 1; ctx.globalCompositeOperation = 'source-over';
      }
      return L;
    }
    return { draw, layout, walkState, cutStep, json };
  }

  function rgb(c) { return `rgb(${c[0] | 0},${c[1] | 0},${c[2] | 0})`; }

  // URL values: ?band=.4&mut=.25&seed=7&off=leaf,line&part=vine (OLED names or full ids)
  function fromQuery(q) {
    const u = new URLSearchParams(q), out = { on: {} };
    for (const [k, v] of u) {
      if (k === 'off') { v.split(',').forEach(n => { const id = SHORT[n.toLowerCase()] || n; out.on[id] = false; }); continue; }
      if (k === 'part') { out.part = v; continue; }
      const id = SHORT[k.toLowerCase()] || (k in DEF ? k : null);
      if (id) out[id] = id === 'pat_seed' ? parseInt(v, 10) : clamp01(parseFloat(v));
    }
    return out;
  }

  // one frame of a sound.json (tools/sound.py) as the snd of draw(): beat = how many beats have passed at frame k
  function soundAt(S, k) {
    const f = S.frames[Math.max(0, Math.min(S.frames.length - 1, k))];
    let beat = 0; while (beat < S.beats.length && S.beats[beat] <= k) beat++;
    return { bass: f[0], mid: f[1], treb: f[2], bass_att: f[3], mid_att: f[4], treb_att: f[5], pos: f[6], beat };
  }

  root.VJPattern = { create, PARAMS, DEF, OFF, fromQuery, soundAt };
})(typeof window !== 'undefined' ? window : globalThis);
