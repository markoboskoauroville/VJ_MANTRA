/* VJ Mantra RECORDER, the page side (v8, 20.12.2026). Marko: "in the recorder screen I can choose which layers of visualization
   I am recording, and also which resolution and which frame rate". The file is made from the chosen layers ONLY: the E16, the
   help line, hover marks and every other control live in SwiftUI outside this page and are never in it.

   How (measured 20.12.2026 in a WKWebView on this Mac: 300 of 300 frames at 1080p 60 fps, 187 MB/s, no drop):
   - while recording the stage canvas is drawn at the recording size (VJRec.size(), read by index.html size())
   - right after viz.render() (the picture is still in the drawing buffer) the frame is copied into a texture, the chosen top
     layers (one 2D canvas, VJLayers.recCompose) are laid over it, and one shader packs the result as NV12 (BT.709 video range:
     the Y plane, then Cb Cr interleaved at half size) into a (W/4) x (H*1.5) RGBA target; readPixels gives the NV12 bytes in order
   - the bytes go over a WebSocket to the app (VideoRec.swift), which writes ProRes 422 or H.264 with AVAssetWriter
   - message = 16-byte header ("VJR1", frame index, W, H as u32 little endian) + W*H*1.5 bytes
   Swift asks for a frame by passing its index to vj.tick(l, r, ix); a frame the socket cannot take (backed up) is skipped and the
   app repeats the previous one at that time and counts it as dropped.
   A layer fed into the visualization (the milk way) is part of the visualization's own pixels: while recording, a fed layer that
   is NOT chosen stops being fed (the live picture loses it too), so the file never holds a layer that was switched off.
*/
(function (root) {
  'use strict';
  const VS = `#version 300 es
in vec2 p; void main(){ gl_Position = vec4(p, 0.0, 1.0); }`;
  const FS = `#version 300 es
precision highp float; precision highp int;
uniform sampler2D vis; uniform sampler2D lay; uniform int W; uniform int H; uniform int useVis; uniform int useLay;
uniform int bgra; uniform int key;
out vec4 o;
vec4 pxa(int x, int r) {                      // v15 ProRes 4444: straight colour + alpha (the layers 'over' the visualization)
  vec4 v = vec4(0.0);
  if (useVis == 1) { vec3 c = texelFetch(vis, ivec2(x, H - 1 - r), 0).rgb; float a = key == 1 ? max(c.r, max(c.g, c.b)) : 1.0;
                     v = vec4(a > 0.0 ? c / a : vec3(0.0), a); }          // key: black is see-through, the colour kept straight
  if (useLay == 1) { vec4 l = texelFetch(lay, ivec2(x, r), 0); float a = l.a + v.a * (1.0 - l.a);
                     v = vec4(a > 0.0 ? (l.rgb * l.a + v.rgb * v.a * (1.0 - l.a)) / a : vec3(0.0), a); }
  return clamp(v, 0.0, 1.0);
}
vec3 px(int x, int r) {                       // the picture at column x, row r counted from the TOP
  vec3 c = useVis == 1 ? texelFetch(vis, ivec2(x, H - 1 - r), 0).rgb : vec3(0.0);   // GL rows run bottom-up
  if (useLay == 1) { vec4 l = texelFetch(lay, ivec2(x, r), 0); c = mix(c, l.rgb, l.a); } // the 2D canvas upload runs top-down
  return clamp(c, 0.0, 1.0);
}
float Y(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }
void main() {
  int cx = int(gl_FragCoord.x), r = int(gl_FragCoord.y);
  if (bgra == 1) { vec4 c = pxa(cx, r); o = vec4(c.b, c.g, c.r, c.a); return; }   // one pixel per texel, BGRA byte order
  if (r < H) {                                 // Y plane: 4 luma bytes per RGBA texel
    int x = cx * 4;
    o = vec4(Y(px(x, r)), Y(px(x + 1, r)), Y(px(x + 2, r)), Y(px(x + 3, r))) * (219.0 / 255.0) + 16.0 / 255.0;
  } else {                                     // CbCr plane: 2 pairs per RGBA texel, each the mean of 2x2 pixels
    int rr = (r - H) * 2;
    vec4 q;
    for (int j = 0; j < 2; j++) {
      int x = cx * 4 + j * 2;
      vec3 c = (px(x, rr) + px(x + 1, rr) + px(x, rr + 1) + px(x + 1, rr + 1)) * 0.25;
      float y = Y(c);
      vec2 cbcr = vec2((c.b - y) / 1.8556, (c.r - y) / 1.5748) * (224.0 / 255.0) + 128.0 / 255.0;
      if (j == 0) q.xy = cbcr; else q.zw = cbcr;
    }
    o = q;
  }
}`;
  let on = false, W = 0, H = 0, ws = null, opened = false, chosen = {}, gl = null, g = null, buf = null, lay = null;
  let bgra = false, key = false, offline = false;   // v15: ProRes 4444 (BGRA + alpha, "VJR2"); key = black is see-through; offline = never skip
  let sent = 0, skipped = 0, last = -1;

  function setup(glc) {
    if (g && gl === glc) return g;
    gl = glc;
    const sh = (t, s) => { const x = gl.createShader(t); gl.shaderSource(x, s); gl.compileShader(x); if (!gl.getShaderParameter(x, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(x)); return x; };
    const prog = gl.createProgram();
    gl.attachShader(prog, sh(gl.VERTEX_SHADER, VS)); gl.attachShader(prog, sh(gl.FRAGMENT_SHADER, FS)); gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prog));
    const vao = gl.createVertexArray(), vb = gl.createBuffer();
    gl.bindVertexArray(vao); gl.bindBuffer(gl.ARRAY_BUFFER, vb);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
    const loc = gl.getAttribLocation(prog, 'p'); gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
    gl.bindVertexArray(null);
    const tex = () => { const t = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, t);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE); return t; };
    g = { prog, vao, vis: tex(), lay: tex(), out: tex(), fb: gl.createFramebuffer(), w: 0, h: 0,
          u: { vis: gl.getUniformLocation(prog, 'vis'), lay: gl.getUniformLocation(prog, 'lay'), W: gl.getUniformLocation(prog, 'W'), H: gl.getUniformLocation(prog, 'H'),
               useVis: gl.getUniformLocation(prog, 'useVis'), useLay: gl.getUniformLocation(prog, 'useLay'),
               bgra: gl.getUniformLocation(prog, 'bgra'), key: gl.getUniformLocation(prog, 'key') } };
    gl.bindTexture(gl.TEXTURE_2D, null);
    return g;
  }
  function sizeTo(w, h) {                       // (re)allocate the textures for a W x H recording
    if (g.w === w && g.h === h && g.bgra === bgra) return;
    // the stage context has alpha:false (an RGB8 drawing buffer): a copy into RGBA8 is INVALID_OPERATION (measured), RGB8 matches
    gl.bindTexture(gl.TEXTURE_2D, g.vis); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGB8, w, h, 0, gl.RGB, gl.UNSIGNED_BYTE, null);
    gl.bindTexture(gl.TEXTURE_2D, g.lay); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    if (bgra) { gl.bindTexture(gl.TEXTURE_2D, g.out); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null); }
    else { gl.bindTexture(gl.TEXTURE_2D, g.out); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w / 4, h * 3 / 2, 0, gl.RGBA, gl.UNSIGNED_BYTE, null); }
    gl.bindFramebuffer(gl.FRAMEBUFFER, g.fb); gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, g.out, 0);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.bindTexture(gl.TEXTURE_2D, null);
    g.w = w; g.h = h; g.bgra = bgra;
  }
  const outW = () => bgra ? W : W / 4, outH = () => bgra ? H : H * 3 / 2;

  // o = {port, w, h, layers: {visualization, pattern, image, text}, alpha?: true (BGRA for ProRes 4444), key?: true, offline?: true}
  // -> a Promise that resolves when the socket is open
  function start(o) {
    stop();
    W = Math.max(16, (o.w | 0) & ~3); H = Math.max(16, (o.h | 0) & ~1);
    const L = o.layers || {};
    chosen = { visualization: L.visualization !== false, pattern: !!L.pattern, image: !!L.image, text: !!L.text };
    if (root.VJLayers && VJLayers.recNoFeed) VJLayers.recNoFeed(chosen.visualization ? { pattern: !chosen.pattern, image: !chosen.image, text: !chosen.text } : {});
    bgra = !!o.alpha; key = bgra && !!o.key; offline = !!o.offline;
    buf = new Uint8Array(16 + (bgra ? W * H * 4 : W * H * 3 / 2));
    const hv = new DataView(buf.buffer);                // "VJR2" BGRA, "VJR1" NV12
    hv.setUint32(0, bgra ? 0x3252_4A56 : 0x3152_4A56, true); hv.setUint32(8, W, true); hv.setUint32(12, H, true);
    lay = lay || document.createElement('canvas'); lay.width = W; lay.height = H;
    sent = 0; skipped = 0; last = -1; on = true; opened = false;
    if (root.dispatchEvent) root.dispatchEvent(new Event('resize'));             // index.html size() takes the recording size now
    return new Promise(res => {
      ws = new WebSocket('ws://127.0.0.1:' + (o.port | 0) + (offline ? '/clean' : '/rec'));
      ws.binaryType = 'arraybuffer';
      ws.onopen = () => { opened = true; res(JSON.stringify({ ok: true, w: W, h: H })); };
      ws.onerror = () => { res(JSON.stringify({ ok: false, error: 'the recorder socket did not open' })); };
      ws.onclose = () => { opened = false; };
      setTimeout(() => res(JSON.stringify({ ok: opened, error: opened ? undefined : 'the recorder socket timed out' })), 4000);
    });
  }
  function stop() {
    const r = { sent, skipped, last };
    on = false; opened = false;
    if (ws) { try { ws.close(); } catch (e) {} ws = null; }        // close() still sends what is buffered
    if (root.VJLayers && VJLayers.recNoFeed) VJLayers.recNoFeed({});
    if (root.dispatchEvent) root.dispatchEvent(new Event('resize'));             // back to the window's size
    return JSON.stringify(r);
  }
  /** the stage size while recording (null = the window's) */
  function size() { return on ? [W, H] : null; }

  /** right after viz.render(): capture frame ix of the recording. Returns "" when not recording. */
  function capture(viz, cv, ix) {
    if (!on || ix < 0) return '';
    if (!opened || ws.readyState !== 1) { skipped++; return 'wait'; }
    if (!offline && ws.bufferedAmount > 4 * buf.length) { skipped++; return 'busy'; }
    if (cv.width !== W || cv.height !== H) { skipped++; return 'size'; }
    const glc = viz.renderer.gl;
    setup(glc); sizeTo(W, H);
    // 1 the picture as rendered (the default framebuffer, still holding this frame) into the vis texture
    gl.activeTexture(gl.TEXTURE0); if (gl.bindSampler) gl.bindSampler(0, null);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
    gl.bindTexture(gl.TEXTURE_2D, g.vis);
    if (chosen.visualization) gl.copyTexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 0, 0, W, H);
    // 2 the chosen layers that are not inside the visualization, on one canvas
    let useLay = 0;
    if (root.VJLayers && VJLayers.recCompose) {
      const c = lay.getContext('2d');
      if (VJLayers.recCompose(c, W, H, chosen, chosen.visualization)) {
        useLay = 1;
        gl.activeTexture(gl.TEXTURE1); if (gl.bindSampler) gl.bindSampler(1, null);
        gl.bindTexture(gl.TEXTURE_2D, g.lay);
        gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false); gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
        gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, gl.RGBA, gl.UNSIGNED_BYTE, lay);
      }
    }
    // 3 pack NV12 and read it back
    gl.bindFramebuffer(gl.FRAMEBUFFER, g.fb);
    gl.viewport(0, 0, outW(), outH());
    gl.disable(gl.BLEND); gl.disable(gl.SCISSOR_TEST);
    gl.useProgram(g.prog); gl.bindVertexArray(g.vao);
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, g.vis); gl.uniform1i(g.u.vis, 0);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, g.lay); gl.uniform1i(g.u.lay, 1);
    gl.uniform1i(g.u.W, W); gl.uniform1i(g.u.H, H);
    gl.uniform1i(g.u.useVis, chosen.visualization ? 1 : 0); gl.uniform1i(g.u.useLay, useLay);
    gl.uniform1i(g.u.bgra, bgra ? 1 : 0); gl.uniform1i(g.u.key, key ? 1 : 0);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    gl.readPixels(0, 0, outW(), outH(), gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(buf.buffer, 16));
    gl.bindVertexArray(null);
    gl.bindTexture(gl.TEXTURE_2D, null); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, cv.width, cv.height);
    new DataView(buf.buffer).setUint32(4, ix >>> 0, true);
    ws.send(buf);                                  // copied now: buf is free again
    sent++; last = ix;
    return 'ok';
  }
  function state() { return JSON.stringify({ on, opened, w: W, h: H, sent, skipped, last, chosen, bgra, key, offline }); }
  /** v15 offline (the clean re-render): wait until the socket has room, so no frame is ever skipped */
  async function drain() { while (ws && ws.readyState === 1 && ws.bufferedAmount > 2 * buf.length) await new Promise(r => setTimeout(r, 2)); }
  /** v15: close and wait until everything buffered has gone */
  async function finish() { if (ws) { while (ws.readyState === 1 && ws.bufferedAmount > 0) await new Promise(r => setTimeout(r, 5)); } return stop(); }

  root.VJRec = { start, stop, size, capture, state, drain, finish };
})(window);
