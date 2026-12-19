// hook.js: the knob hook of VJ Mantra, ONE module for the stage (index.html) and the offline take render (take_render.html) (VJ4).
// Before loadPreset every knob's line is appended to the preset's equation TEXT (butterchurn compiles frame_eqs_str / pixel_eqs_str
// inside loadPreset). Needs the globals OV, SW, OUT (value offsets, switches, the values read back) of the page.
(function (root) {
// butterchurn's own per-frame names (measured 19.12.2026 with Object.keys(a) in a frame equation)
const KNOWN = new Set(("decay,gammaadj,echo_zoom,echo_alpha,echo_orient,red_blue,brighten,darken,wrap,darken_center,solarize,invert,fshader," +
  "b1n,b2n,b3n,b1x,b2x,b3x,b1ed,wave_mode,additivewave,wave_dots,wave_thick,wave_a,wave_scale,wave_smoothing,wave_mystery," +
  "modwavealphabyvolume,modwavealphastart,modwavealphaend,wave_r,wave_g,wave_b,wave_x,wave_y,wave_brighten,mv_x,mv_y,mv_dx,mv_dy," +
  "mv_l,mv_r,mv_g,mv_b,mv_a,warpanimspeed,warpscale,zoomexp,zoom,rot,cx,cy,dx,dy,warp,sx,sy,ob_size,ob_r,ob_g,ob_b,ob_a,ib_size," +
  "ib_r,ib_g,ib_b,ib_a").split(","));
const ALIAS = { gamma: "gammaadj", fGammaAdj: "gammaadj", fZoomExponent: "zoomexp", fWarpAnimSpeed: "warpanimspeed", fWarpScale: "warpscale",
  fDecay: "decay", bTexWrap: "wrap", nWaveMode: "wave_mode", fWaveAlpha: "wave_a", fWaveScale: "wave_scale", fWaveSmoothing: "wave_smoothing",
  fWaveParam: "wave_mystery", bWaveThick: "wave_thick", bWaveDots: "wave_dots", bAdditiveWaves: "additivewave", bMaximizeWaveColor: "wave_brighten",
  fModWaveAlphaStart: "modwavealphastart", fModWaveAlphaEnd: "modwavealphaend", bModWaveAlphaByVolume: "modwavealphabyvolume" };
function resolve(p) {
  for (const n of [p.var, ALIAS[p.key], ALIAS[p.var], (p.key || "").replace(/^[fbn](?=[A-Z])/, "").toLowerCase()]) if (n && KNOWN.has(n)) return n;
  return null;
}

let PARAMS = [];
function setParams(params) { PARAMS = params.map(p => Object.assign({}, p, { name: resolve(p) })); return PARAMS; }
function hooked(src) {
  const q = Object.assign({}, src, { baseVals: Object.assign({}, src.baseVals) });
  let add = "", read = "";
  for (const p of PARAMS) {
    if (!p.name) continue;
    // VJ3: a value knob adds its offset and the sum stays inside the knob's range (rounded for modes and counts); offset 0 =
    // the preset alone, untouched (even where the preset itself goes past the range)
    const lo = +p.lo, hi = +p.hi, rnd = p.kind === "i" ? "Math.round" : "";
    add += p.kind === "b" ? `if(SW.${p.name}!==null&&SW.${p.name}!==undefined)a.${p.name}=SW.${p.name};`
      : `if(OV.${p.name}){a.${p.name}=${rnd}(Math.min(${hi},Math.max(${lo},a.${p.name}+OV.${p.name})));}`;
    read += `OUT.${p.name}=a.${p.name};`;
  }
  q.frame_eqs_str = (src.frame_eqs_str || "") + ";" + add + read;
  if (src.pixel_eqs_str) q.pixel_eqs_str = src.pixel_eqs_str + ";" + add;
  return q;
}

root.VJHook = { KNOWN, ALIAS, resolve, setParams, hooked, params: () => PARAMS };
})(window);
