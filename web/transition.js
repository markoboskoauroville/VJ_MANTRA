/* VJ Mantra TRANSITIONS between visualizations (v14, 20.12.2026). Marko: "Look at the source code of OBS. It has built-in different
   transitions between scenes. I want those transitions in my VJ app ... when I switch by any means the preset of visualization, then
   I have a transition between these two presets, so it's smooth." Seconds or frames: both.

   The kinds and their options follow OBS Studio's plugins/obs-transitions (read for behaviour only, 20.12.2026: names, options, the
   cubic ease of swipe and slide, the switch point of fade to colour, softness and invert of the luma wipe, its list of wipe images).
   NO OBS code or image is copied (OBS is GPL-2): the shaders below are written here, and the luma wipes are drawn by formulas
   that make the same shapes (linear, barn door, iris, clock, box, blinds, checkerboard, spiral ...), not OBS's PNGs.
     cut            the new one at once
     blend          butterchurn's own soft blend between presets ("Blend (engine)": the engine mixes, no second render)
     fade           cross-fade
     swipe          the new one swipes in over the old (swipe out: the old swipes away over the new); left, right, up, down
     slide          the old one slides out, the new one in; left, right, up, down
     fadecolour     the old one fades to a colour, then the new one comes out of it (switch point, default the middle)
     luma           a luma wipe: a grey pattern decides which pixel turns first; pattern, softness, invert

   HOW: both visualizations live in the stage's ONE WebGL context (butterchurn's createVisualizer on the same canvas gets the same
   context; a copy between two contexts cost 16 ms a 1080p frame, measured, too slow). During a transition each tick renders the old
   one and copies the drawing buffer into a texture (same context: a GPU copy), renders the new one, copies it, mixes the two with
   the shader into a texture and blits that onto the stage. The recorder (rec.js) then reads the stage as always. Outside a
   transition nothing extra runs. The new visualization starts from the old picture (its feedback buffer is seeded with it), so it
   grows out of what was there instead of out of black.
   A new switch during a transition: the mixed picture of that moment becomes the "old" side (a still), the new preset goes into the
   visualizer that was leaving; never a jump.
   Clock: while recording, by the recording's frames (exactly L frames: frame k of the transition shows progress (k + 1) / L);
   otherwise by seconds.
*/
(function (root) {
  'use strict';
  const S = { kind: 'fade', len: 1.0, unit: 's', fps: 25, dir: 'left', swipeIn: true, colour: [0, 0, 0], switchPoint: 0.5,
              luma: 'linear-h', softness: 0.1, invert: false };
  const KINDS = ['cut', 'blend', 'fade', 'swipe', 'slide', 'fadecolour', 'luma'];
  const LUMAS = ['linear-h', 'linear-v', 'linear-topleft', 'linear-topright', 'barndoor-h', 'barndoor-v', 'iris', 'clock', 'box',
                 'blinds-h', 'checkerboard', 'spiral', 'fan', 'diamond'];
  const DIRS = { left: [1, 0], right: [-1, 0], up: [0, -1], down: [0, 1] };     // the sampling offset that moves the picture that way
  const VS = `#version 300 es
in vec2 p; out vec2 uv; void main(){ uv = p * 0.5 + 0.5; gl_Position = vec4(p, 0.0, 1.0); }`;
  const FS = `#version 300 es
precision highp float;
in vec2 uv; out vec4 o;
uniform sampler2D A; uniform sampler2D B; uniform float p; uniform int kind; uniform vec2 dir; uniform int swipeIn;
uniform vec3 colour; uniform float sw; uniform int luma; uniform float soft; uniform int inv; uniform float aspect;
const float PI = 3.14159265;
float ease(float t) { return t < 0.5 ? 4.0 * t * t * t : 1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0; }   // cubic in-out
bool inside(vec2 q) { return q.x >= 0.0 && q.x <= 1.0 && q.y >= 0.0 && q.y <= 1.0; }
float lumaOf(vec2 q) {                        // q: 0..1, y UP (GL); a grey value 0..1 = when this pixel turns (0 first)
  vec2 t = vec2(q.x, 1.0 - q.y);              // t: y down, as the pictures are drawn
  vec2 c = t - 0.5; c.x *= aspect;
  if (luma == 0) return t.x;
  if (luma == 1) return t.y;
  if (luma == 2) return (t.x + t.y) * 0.5;
  if (luma == 3) return (1.0 - t.x + t.y) * 0.5;
  if (luma == 4) return abs(t.x - 0.5) * 2.0;
  if (luma == 5) return abs(t.y - 0.5) * 2.0;
  if (luma == 6) return clamp(length(c) / length(vec2(0.5 * aspect, 0.5)), 0.0, 1.0);
  if (luma == 7) return fract(atan(c.x, -c.y) / (2.0 * PI) + 1.0);
  if (luma == 8) return max(abs(t.x - 0.5), abs(t.y - 0.5)) * 2.0;
  if (luma == 9) return fract(t.y * 10.0);
  if (luma == 10) { vec2 g = floor(t * vec2(16.0, 9.0)); return mod(g.x + g.y, 2.0) * 0.5 + t.x * 0.5; }
  if (luma == 11) { float r = length(c) / length(vec2(0.5 * aspect, 0.5)); return fract(atan(c.x, -c.y) / (2.0 * PI) + 1.0) * 0.5 + r * 0.5; }
  if (luma == 12) return fract(atan(c.x, -c.y) / (2.0 * PI) * 8.0 + 1.0);
  return (abs(c.x / aspect) + abs(c.y)) ;
}
void main() {
  vec4 a = texture(A, uv), b = texture(B, uv);
  if (kind == 2) { o = mix(a, b, p); }
  else if (kind == 3) {                       // swipe
    float e = ease(p);
    if (swipeIn == 1) { vec2 q = uv + dir * (e - 1.0); o = inside(q) ? texture(B, q) : a; }
    else { vec2 q = uv + dir * e; o = inside(q) ? texture(A, q) : b; }
  }
  else if (kind == 4) {                       // slide
    float e = ease(p);
    vec2 qa = uv + dir * e, qb = uv + dir * (e - 1.0);
    o = inside(qa) ? texture(A, qa) : texture(B, qb);
  }
  else if (kind == 5) {                       // fade to colour, the switch point sw
    vec4 c = vec4(colour, 1.0);
    o = p < sw ? mix(a, c, smoothstep(0.0, sw, p)) : mix(c, b, smoothstep(sw, 1.0, p));
  }
  else if (kind == 6) {                       // luma wipe
    float l = lumaOf(uv); if (inv == 1) l = 1.0 - l;
    float s = max(soft, 0.0001);
    float m = clamp((p * (1.0 + s) - l) / s, 0.0, 1.0);
    o = mix(a, b, m);
  }
  else { o = b; }
  o.a = 1.0;
}`;
  const SEED = `#version 300 es
precision highp float; in vec2 uv; out vec4 o; uniform sampler2D A; void main(){ o = vec4(texture(A, uv).rgb, 1.0); }`;

  let gl = null, g = null;
  const LOG = [];          // [recorded frame, progress, kind] of every recorded transition frame: the frame-count proof
  let run = null;          // {from: viz|null (null = the still in texS), to: viz, t0, n0, L, secs, seeded}
  function setup(glc) {
    if (g && gl === glc) return g;
    gl = glc;
    const sh = (t, s) => { const x = gl.createShader(t); gl.shaderSource(x, s); gl.compileShader(x); if (!gl.getShaderParameter(x, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(x)); return x; };
    const prog = (fs) => { const pr = gl.createProgram(); gl.attachShader(pr, sh(gl.VERTEX_SHADER, VS)); gl.attachShader(pr, sh(gl.FRAGMENT_SHADER, fs)); gl.linkProgram(pr); if (!gl.getProgramParameter(pr, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(pr)); return pr; };
    const mix = prog(FS), seed = prog(SEED);
    const vao = gl.createVertexArray(), vb = gl.createBuffer();
    gl.bindVertexArray(vao); gl.bindBuffer(gl.ARRAY_BUFFER, vb);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
    for (const pr of [mix, seed]) { const l = gl.getAttribLocation(pr, 'p'); if (l >= 0) { gl.enableVertexAttribArray(l); gl.vertexAttribPointer(l, 2, gl.FLOAT, false, 0, 0); } }
    gl.bindVertexArray(null);
    const u = {}; for (const n of ['A', 'B', 'p', 'kind', 'dir', 'swipeIn', 'colour', 'sw', 'luma', 'soft', 'inv', 'aspect']) u[n] = gl.getUniformLocation(mix, n);
    g = { mix, seed, vao, u, uSeed: gl.getUniformLocation(seed, 'A'), w: 0, h: 0, texA: null, texB: null, texM: null, texS: null, fbM: gl.createFramebuffer(), fbS: gl.createFramebuffer() };
    return g;
  }
  function tex(internal, format, w, h) {
    const t = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texImage2D(gl.TEXTURE_2D, 0, internal, w, h, 0, format, gl.UNSIGNED_BYTE, null);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return t;
  }
  function sizeTo(w, h) {
    if (g.w === w && g.h === h) return;
    for (const k of ['texA', 'texB', 'texM', 'texS']) if (g[k]) gl.deleteTexture(g[k]);
    // the stage's drawing buffer is RGB8 (alpha:false): copies go into RGB8 textures (rec.js lesson); the mix target is RGBA8
    g.texA = tex(gl.RGB8, gl.RGB, w, h); g.texB = tex(gl.RGB8, gl.RGB, w, h);
    g.texM = tex(gl.RGBA8, gl.RGBA, w, h); g.texS = tex(gl.RGBA8, gl.RGBA, w, h);
    gl.bindTexture(gl.TEXTURE_2D, null);
    g.w = w; g.h = h;
  }
  function copyStage(t, w, h) {
    gl.activeTexture(gl.TEXTURE0); if (gl.bindSampler) gl.bindSampler(0, null);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
    gl.bindTexture(gl.TEXTURE_2D, t); gl.copyTexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 0, 0, w, h);
    gl.bindTexture(gl.TEXTURE_2D, null);
  }
  function quad(prog) {
    gl.disable(gl.BLEND); gl.disable(gl.SCISSOR_TEST); gl.disable(gl.DEPTH_TEST);
    gl.useProgram(prog); gl.bindVertexArray(g.vao); gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4); gl.bindVertexArray(null);
  }

  /** frames of the transition at the recorder's frame rate, and its seconds (the two shown together) */
  function frames() { return Math.max(1, Math.round(S.unit === 'f' ? S.len : S.len * S.fps)); }
  function seconds() { return S.unit === 'f' ? S.len / S.fps : S.len; }

  /** a switch was asked: from = the visualizer showing now, to = the other one with the new preset already loaded.
      clock = {rec: true, rf: the recording's frame position now} or {rec: false} */
  function begin(from, to, clock) {
    const was = run;
    run = { from, to, t0: performance.now(), n0: clock && clock.rec ? Math.floor(clock.rf) + 1 : -1, L: frames(), secs: seconds(), seeded: false, still: false };
    if (was && g) {                                   // a switch during a transition: the mixed picture of that moment is the old side
      const t = g.texS; g.texS = g.texM; g.texM = t;  // (texM holds the last mixed frame)
      run.from = null; run.still = true;
    }
    return run;
  }
  function active() { return !!run; }
  function cancel() { run = null; }
  /** progress 0..1 now. rec: the frame index this tick captures (>= 0) or -1; rf: the recording's frame position (-1 = not recording) */
  function progress(rec, rf) {
    if (run.n0 >= 0 && rf >= 0) {
      const n = rec >= 0 ? rec : Math.floor(rf);
      return Math.max(0, Math.min(1, (n - run.n0 + 1) / run.L));
    }
    if (run.n0 >= 0 && rf < 0) run.n0 = -1;            // the recording stopped meanwhile: go on by seconds
    return run.secs <= 0 ? 1 : Math.max(0, Math.min(1, (performance.now() - run.t0) / (run.secs * 1000)));
  }

  /** one tick during a transition (instead of the plain render). render(viz) renders one visualizer onto the stage.
      Returns 'done' when it ended this tick (the stage then holds the new picture). */
  function frame(glc, w, h, render, rec, rf) {
    setup(glc); sizeTo(w, h);
    const p = progress(rec, rf);
    if (rec >= 0) { LOG.push([rec, Math.round(p * 1e4) / 1e4, S.kind]); if (LOG.length > 5000) LOG.splice(0, LOG.length - 5000); }
    if (run.from) { render(run.from); copyStage(g.texA, w, h); }
    if (!run.seeded) {                                 // the new one starts from the old picture (its feedback buffer seeded)
      const r = run.to.renderer;
      gl.bindFramebuffer(gl.FRAMEBUFFER, r.targetFrameBuffer); gl.viewport(0, 0, r.texsizeX, r.texsizeY);
      gl.activeTexture(gl.TEXTURE0); if (gl.bindSampler) gl.bindSampler(0, null);
      gl.bindTexture(gl.TEXTURE_2D, run.from ? g.texA : g.texS);
      gl.useProgram(g.seed); gl.uniform1i(g.uSeed, 0); quad(g.seed);      // (a uniform before useProgram was GL error 1282)
      gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.bindTexture(gl.TEXTURE_2D, null);
      run.seeded = true;
    }
    render(run.to);
    if (p >= 1) { run = null; return 'done'; }          // the stage shows the new one alone
    copyStage(g.texB, w, h);
    // mix into texM, then onto the stage
    gl.bindFramebuffer(gl.FRAMEBUFFER, g.fbM);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, g.texM, 0);
    gl.viewport(0, 0, w, h);
    gl.activeTexture(gl.TEXTURE0); if (gl.bindSampler) gl.bindSampler(0, null); gl.bindTexture(gl.TEXTURE_2D, run.from ? g.texA : g.texS);
    gl.activeTexture(gl.TEXTURE1); if (gl.bindSampler) gl.bindSampler(1, null); gl.bindTexture(gl.TEXTURE_2D, g.texB);
    gl.useProgram(g.mix);
    const u = g.u, d = DIRS[S.dir] || DIRS.left;
    gl.uniform1i(u.A, 0); gl.uniform1i(u.B, 1); gl.uniform1f(u.p, p);
    gl.uniform1i(u.kind, Math.max(0, KINDS.indexOf(S.kind))); gl.uniform2f(u.dir, d[0], d[1]); gl.uniform1i(u.swipeIn, S.swipeIn ? 1 : 0);
    gl.uniform3f(u.colour, S.colour[0], S.colour[1], S.colour[2]); gl.uniform1f(u.sw, Math.min(0.99, Math.max(0.01, S.switchPoint)));
    gl.uniform1i(u.luma, Math.max(0, LUMAS.indexOf(S.luma))); gl.uniform1f(u.soft, S.softness); gl.uniform1i(u.inv, S.invert ? 1 : 0);
    gl.uniform1f(u.aspect, w / h);
    quad(g.mix);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, g.fbM); gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, null);
    gl.blitFramebuffer(0, 0, w, h, 0, 0, w, h, gl.COLOR_BUFFER_BIT, gl.NEAREST);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null); gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, null); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, null);
    gl.viewport(0, 0, w, h);
    return p;
  }

  function set(o) {
    o = typeof o === 'string' ? JSON.parse(o) : (o || {});
    if (KINDS.includes(o.kind)) S.kind = o.kind;
    if (o.len != null && isFinite(+o.len) && +o.len >= 0) S.len = +o.len;
    if (o.unit === 's' || o.unit === 'f') S.unit = o.unit;
    if (o.fps != null && +o.fps > 0) S.fps = +o.fps;
    if (DIRS[o.dir]) S.dir = o.dir;
    if ('swipeIn' in o) S.swipeIn = !!o.swipeIn;
    if (Array.isArray(o.colour) && o.colour.length === 3) S.colour = o.colour.map(x => Math.min(1, Math.max(0, +x || 0)));
    if (o.switchPoint != null) S.switchPoint = Math.min(0.99, Math.max(0.01, +o.switchPoint));
    if (LUMAS.includes(o.luma)) S.luma = o.luma;
    if (o.softness != null) S.softness = Math.min(1, Math.max(0, +o.softness));
    if ('invert' in o) S.invert = !!o.invert;
    return state();
  }
  function state() { return JSON.stringify(Object.assign({ frames: frames(), seconds: seconds(), running: !!run, kinds: KINDS, lumas: LUMAS }, S)); }

  /** v15: a preset switch, shared by the stage (index.html) and the offline renderer (take_render.html) so both switch the same way.
      cur = the visualizer showing; spare() = the other one; pr = the hooked preset; rf = the recording's (or gang's) frame position,
      -1 = none. Returns the visualizer that shows from now on. */
  function load(cur, spare, pr, blend, rf) {
    if (blend === 0 || S.kind === 'cut') { cancel(); cur.loadPreset(pr, 0); return cur; }        // the start, and Cut
    if (S.kind === 'blend') { cancel(); cur.loadPreset(pr, seconds()); return cur; }             // Blend (engine): butterchurn's own
    const to = spare();                                  // every other kind: the new preset in the other visualizer, mixed
    to.loadPreset(pr, 0);
    begin(cur, to, { rec: rf >= 0, rf });
    return to;
  }

  root.VJTrans = { log: () => JSON.stringify(LOG), begin, frame, active, cancel, set, state, frames, seconds, load, get kind() { return S.kind; } };
})(window);
