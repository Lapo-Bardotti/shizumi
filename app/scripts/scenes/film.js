// Films one clip of the painted landscape (scripts/scenes/painting.html) frame by frame, by stepping the
// painting's own clock, so the result does not depend on how fast the machine draws. Needs Playwright with
// Chromium; on a Mac it draws with the GPU, elsewhere through SwiftShader (about 2 s a frame).
// Usage: node scripts/scenes/film.js <dawn|day|dusk|night> <clear|cloudy|rain> <frames folder>
const { chromium } = require('playwright');
const path = require('node:path');
const fs = require('node:fs');

const HOUR = { dawn: 'amanhecer', day: 'dia', dusk: 'entardecer', night: 'noite' };
const SKY = { clear: 'limpo', cloudy: 'nublado', rain: 'chuva' };
// Everything in the painting returns to its start after SECONDS, so the last frame runs into the first.
const SECONDS = 10, FPS = 24;
const [light, weather, out] = process.argv.slice(2);
if (!HOUR[light] || !SKY[weather] || !out) {
  console.error('Usage: node scripts/scenes/film.js <dawn|day|dusk|night> <clear|cloudy|rain> <frames folder>');
  process.exit(64);
}

(async () => {
  const browser = await chromium.launch({
    args: process.platform === 'darwin'
      ? ['--use-angle=metal', '--ignore-gpu-blocklist']
      : ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'],
  });
  const page = await browser.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 1 });
  const file = path.resolve(__dirname, 'painting.html');
  await page.goto(`file://${file}?hora=${HOUR[light]}&clima=${SKY[weather]}&limpa`);
  await page.waitForFunction(() => typeof P !== 'undefined' && P);
  fs.mkdirSync(out, { recursive: true });
  for (let i = 0; i < SECONDS * FPS; i++) {
    // The page draws on the next frame after its clock moves; two frames make sure it has.
    await page.evaluate(
      ([t, cycle]) => new Promise((done) => { P.tempo(t, cycle); requestAnimationFrame(() => requestAnimationFrame(done)); }),
      [4 * SECONDS + i / FPS, SECONDS]);
    await page.screenshot({ path: path.join(out, `${String(i).padStart(4, '0')}.jpg`), type: 'jpeg', quality: 95 });
  }
  await browser.close();
})();
