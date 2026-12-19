/* VJ Mantra, the MILKDROP WAY (VJ6, 19.12.2026): the pattern is the engine's picture.
   Every frame, before butterchurn renders, the pattern canvas is painted into butterchurn's feedback buffer (the texture
   the warp mesh reads as "the last frame"). So the preset's own motion (zoom, rotation, warp, echo, decay) smears, spins and
   dissolves the didgeridoo bands to the sound, and the pattern keeps coming back as long as it is fed. No engine patch:
   butterchurn 2.6.7 keeps the last frame in renderer.targetTexture until render() swaps it into prevTexture.

   const F = VJFeed.create(viz);         // viz = butterchurn.createVisualizer(...)
   F.feed(patternCanvas, alpha);         // alpha 0..1 = how much of the pattern replaces the buffer this frame
   viz.render({audioLevels, elapsedTime});
   VJ8 (19.12.2026): the canvas's own alpha counts (alpha * pixel alpha), so a PNG with transparency replaces only its
   painted pixels; an opaque canvas (the pattern) feeds exactly as before.
*/
(function (root) {
  'use strict';
  const VS = `#version 300 es
in vec2 p; out vec2 uv;
void main(){ uv = p * 0.5 + 0.5; gl_Position = vec4(p, 0.0, 1.0); }`;
  const FS = `#version 300 es
precision mediump float;
in vec2 uv; uniform sampler2D tex; uniform float alpha; out vec4 o;
void main(){ vec4 c = texture(tex, uv); o = vec4(c.rgb, alpha * c.a); }`;

  function create(viz) {
    const r = viz.renderer, gl = r.gl;
    function sh(type, src) { const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s)); return s; }
    const prog = gl.createProgram();
    gl.attachShader(prog, sh(gl.VERTEX_SHADER, VS)); gl.attachShader(prog, sh(gl.FRAGMENT_SHADER, FS)); gl.linkProgram(prog);
    const loc = gl.getAttribLocation(prog, 'p'), uA = gl.getUniformLocation(prog, 'alpha'), uT = gl.getUniformLocation(prog, 'tex');
    const vao = gl.createVertexArray(), buf = gl.createBuffer();
    gl.bindVertexArray(vao);
    gl.bindBuffer(gl.ARRAY_BUFFER, buf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
    gl.bindVertexArray(null);
    const tex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);

    function feed(canvas, alpha) {
      if (!(alpha > 0)) return;
      // butterchurn leaves its own state behind (a sampler object on unit 0, another active unit): reset what we use
      gl.activeTexture(gl.TEXTURE0);
      if (gl.bindSampler) gl.bindSampler(0, null);
      gl.bindTexture(gl.TEXTURE_2D, tex);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, true);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, canvas);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
      gl.bindFramebuffer(gl.FRAMEBUFFER, r.targetFrameBuffer);
      gl.viewport(0, 0, r.texsizeX, r.texsizeY);
      gl.useProgram(prog);
      gl.bindVertexArray(vao);
      gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, tex); gl.uniform1i(uT, 0);
      gl.uniform1f(uA, Math.min(1, alpha));
      gl.enable(gl.BLEND); gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      gl.disable(gl.BLEND);
      gl.bindVertexArray(null);
      gl.bindTexture(gl.TEXTURE_2D, null);
    }
    return { feed };
  }
  root.VJFeed = { create };
})(typeof window !== 'undefined' ? window : globalThis);
