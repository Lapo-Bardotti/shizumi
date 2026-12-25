// Redraws Tabler icons with a pencil stroke (Rough.js). Output: an SVG sprite.
// Usage: npm i --prefix /tmp/ic roughjs@4.6.6 @tabler/icons@3.60.0 && node site/tools/build-icons.mjs /tmp/ic/node_modules /tmp/sprite.svg <names...>
// The generated sprite is pasted right after <body> in site/public/index.html.
import fs from 'node:fs'; import path from 'node:path'; import { createRequire } from 'node:module';
const [mods, out, ...names] = process.argv.slice(2);
const require = createRequire(path.join(mods, 'x.js'));
const rough = require('roughjs/bundled/rough.cjs.js');
const gen = rough.generator();
const STYLE = { roughness: 0.8, bowing: 1.2, disableMultiStroke: false, preserveVertices: false, maxRandomnessOffset: 0.9, strokeWidth: 1.5 };
const seedOf = s => { let h = 2166136261; for (const c of s) { h ^= c.charCodeAt(0); h = Math.imul(h, 16777619); } return (h >>> 0) % 2147483646 + 1; };
const attr = (tag, k) => { const m = tag.match(new RegExp(`\\s${k}="([^"]*)"`)); return m ? m[1] : null; };
const num = (t, k, d = 0) => parseFloat(attr(t, k) ?? d);
let sprite = '';
for (const name of names) {
  const src = fs.readFileSync(path.join(mods, '@tabler/icons/icons/outline', name + '.svg'), 'utf8');
  const o = { ...STYLE, seed: seedOf(name) };
  const ds = [];
  for (const tag of src.match(/<(path|circle|rect|line|polyline|ellipse)\b[^>]*>/g) || []) {
    if (/stroke="none"/.test(tag)) continue;
    const kind = tag.match(/^<(\w+)/)[1]; let d;
    if (kind === 'path') d = gen.path(attr(tag, 'd'), o);
    else if (kind === 'circle') d = gen.circle(num(tag, 'cx'), num(tag, 'cy'), num(tag, 'r') * 2, o);
    else if (kind === 'ellipse') d = gen.ellipse(num(tag, 'cx'), num(tag, 'cy'), num(tag, 'rx') * 2, num(tag, 'ry') * 2, o);
    else if (kind === 'line') d = gen.line(num(tag, 'x1'), num(tag, 'y1'), num(tag, 'x2'), num(tag, 'y2'), o);
    else if (kind === 'polyline') d = gen.linearPath(attr(tag, 'points').trim().split(/[\s,]+/).map(Number).reduce((a, v, i) => (i % 2 ? a[a.length - 1].push(v) : a.push([v]), a), []), o);
    else if (kind === 'rect') { const x = num(tag, 'x'), y = num(tag, 'y'), w = num(tag, 'width'), h = num(tag, 'height'), r = num(tag, 'rx');
      d = r ? gen.path(`M${x + r} ${y}h${w - 2 * r}a${r} ${r} 0 0 1 ${r} ${r}v${h - 2 * r}a${r} ${r} 0 0 1 -${r} ${r}h-${w - 2 * r}a${r} ${r} 0 0 1 -${r} -${r}v-${h - 2 * r}a${r} ${r} 0 0 1 ${r} -${r}z`, o) : gen.rectangle(x, y, w, h, o); }
    for (const p of gen.toPaths(d)) ds.push(p.d.replace(/(\d+\.\d{2})\d+/g, '$1'));
  }
  sprite += `<symbol id="i-${name}" viewBox="0 0 24 24"><path d="${ds.join(' ')}"/></symbol>`;
}
fs.writeFileSync(out, `<svg xmlns="http://www.w3.org/2000/svg" class="sprite" width="0" height="0" focusable="false" aria-hidden="true">${sprite}</svg>`);
console.log(out, fs.statSync(out).size);
