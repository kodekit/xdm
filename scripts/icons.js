// Renders assets/icon.svg to the sizes the extension and the app need. Run after changing the drawing:
//   node scripts/icons.js
const { chromium } = require('playwright'), fs = require('fs'), path = require('path');
const root = path.join(__dirname, '..'), svg = fs.readFileSync(path.join(root, 'assets/icon.svg'), 'utf8');
(async () => {
  const browser = await chromium.launch(), page = await browser.newPage();
  const draw = async (size, viewBox, file) => {
    await page.setViewportSize({ width: size, height: size });
    await page.setContent(`<style>*{margin:0}svg{display:block;width:${size}px;height:${size}px}</style>${svg.replace('0 0 1024 1024', viewBox)}`);
    await page.screenshot({ path: path.join(root, file), omitBackground: true });
  };
  await draw(1024, '0 0 1024 1024', 'assets/icon.png');
  for (const size of [16, 32, 48, 128]) await draw(size, size < 48 ? '96 96 832 832' : '76 76 872 872', `Extension/icons/${size}.png`);
  await browser.close();
})();
