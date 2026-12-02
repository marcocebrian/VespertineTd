// The Vinyl style's turntables in a browser (WebGL 2), from the same shader source the app compiles, for
// trying looks without building the app. Needs Node and Playwright's Chromium:
//   python3 cfg.py model=1 view=1 > scene.json && node render.js scene.json deck.png
// SPDX-License-Identifier: GPL-3.0-or-later
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');
// The shared core, cut from the Swift file that holds it.
const dir = path.join(__dirname, '../../Packages/VespertineKit/Sources/VespertineVisualizer/');
const open = 'static let core = #"""';
const cut = f => { const s = fs.readFileSync(dir + f, 'utf8'); return s.slice(s.indexOf(open) + open.length, s.indexOf('"""#', s.indexOf(open))); };
const core = cut('VisualizerVinylShaders.swift') + cut('VisualizerDeckShaders.swift');
const cfg = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const out = process.argv[3];
const src = fs.readFileSync(path.join(__dirname, '../vinyl-preview/prelude.glsl'), 'utf8') + core + fs.readFileSync(path.join(__dirname, 'main.glsl'), 'utf8');
(async () => {
  const b = await chromium.launch({ args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'] });
  const p = await b.newPage();
  p.on('console', m => console.log('page:', m.text()));
  const data = await p.evaluate(async ({ src, cfg }) => {
    const W = cfg.width, H = cfg.height;
    const c = document.createElement('canvas'); c.width = W; c.height = H;
    const gl = c.getContext('webgl2', { preserveDrawingBuffer: true });
    function sh(t, s) { const o = gl.createShader(t); gl.shaderSource(o, s); gl.compileShader(o); if (!gl.getShaderParameter(o, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(o)); return o; }
    const prog = gl.createProgram();
    gl.attachShader(prog, sh(gl.VERTEX_SHADER, '#version 300 es\nvoid main(){vec2 p=vec2((gl_VertexID<<1)&2, gl_VertexID&2);gl_Position=vec4(p*2.0-1.0,0,1);}'));
    gl.attachShader(prog, sh(gl.FRAGMENT_SHADER, src));
    gl.linkProgram(prog); if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prog));
    gl.useProgram(prog);
    // A cover: drawn here, so the preview needs no files.
    const art = document.createElement('canvas'); art.width = art.height = 512;
    const x = art.getContext('2d');
    const g = x.createLinearGradient(0, 0, 512, 512); g.addColorStop(0, cfg.artA || '#d9b38c'); g.addColorStop(1, cfg.artB || '#3b2a4f');
    x.fillStyle = g; x.fillRect(0, 0, 512, 512);
    x.fillStyle = 'rgba(255,240,220,0.85)'; x.beginPath(); x.arc(330, 200, 90, 0, 7); x.fill();
    x.fillStyle = '#1a1420'; x.fillRect(0, 380, 512, 132);
    x.fillStyle = '#f3e9dc'; x.font = 'bold 54px Helvetica'; x.fillText('NOCTURNE', 40, 460);
    const tex = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, art);
    gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
    const u = n => gl.getUniformLocation(prog, n);
    gl.uniform2f(u('uSize'), W, H);
    for (const k of ['cam0', 'cam1', 'cam2', 'cam3', 'deck0', 'deck1', 'deck2', 'deck3', 'misc', 'keep']) gl.uniform4fv(u('u' + k[0].toUpperCase() + k.slice(1)), cfg[k]);
    gl.uniform4fv(u('uRec0'), cfg.rec0); gl.uniform4fv(u('uRec1'), cfg.rec1); gl.uniform4fv(u('uTint'), cfg.tint);
    const gaps = new Float32Array(32); cfg.gaps.forEach((v, i) => gaps[i] = v); gl.uniform4fv(u('uGaps'), gaps);
    gl.uniform4fv(u('uArm0'), cfg.arm0); gl.uniform4fv(u('uArm1'), cfg.arm1); gl.uniform4fv(u('uArm2'), cfg.arm2); gl.uniform4fv(u('uPose'), cfg.pose); gl.uniform4fv(u('uArm3'), cfg.arm3 || [0, 0, 0, 0]);
    gl.uniform1i(u('uArt'), 0);
    gl.viewport(0, 0, W, H); gl.drawArrays(gl.TRIANGLES, 0, 3); gl.finish();
    return c.toDataURL('image/png');
  }, { src, cfg });
  fs.writeFileSync(out, Buffer.from(data.split(',')[1], 'base64'));
  await b.close();
})().catch(e => { console.error(e.message); process.exit(1); });
