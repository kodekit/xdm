// Renders Extension/icon.svg for Chrome, which takes no SVG for the toolbar and the list of extensions.
// Run after changing the drawing:   node scripts/icons.js
const { chromium } = require('playwright'), fs = require('fs'), path = require('path');
const folder = path.join(__dirname, '../Extension'), svg = fs.readFileSync(path.join(folder, 'icon.svg'), 'utf8');
(async () => {
  const browser = await chromium.launch(), page = await browser.newPage();
  for (const size of [16, 32, 48, 128]) {
    await page.setViewportSize({ width: size, height: size });
    await page.setContent(`<style>*{margin:0}svg{display:block;width:${size}px;height:${size}px}</style>${svg.replace('0 0 1024 1024', size < 48 ? '96 96 832 832' : '76 76 872 872')}`);
    await page.screenshot({ path: path.join(folder, `icons/${size}.png`), omitBackground: true });
  }
  await browser.close();
})();
