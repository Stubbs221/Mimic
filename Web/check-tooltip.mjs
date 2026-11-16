// Created by Василий Маслов on 15.11.2026.
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {mkdir, readFile} from 'node:fs/promises';
import {createRequire} from 'node:module';
import {build} from 'esbuild';

const require = createRequire(import.meta.url);
const {chromium} = require(process.env.MIMIC_PLAYWRIGHT_MODULE ?? 'playwright');
const packaged = await readFile(new URL('../Sources/MimicMCP/Resources/panel.html', import.meta.url), 'utf8');
const codexHost = `
export class App {
 constructor() { window.tooltipFixtureApp = this; }
 async connect() {}
 getHostContext() { return null; }
 getHostCapabilities() { return {}; }
 async updateModelContext() {}
 async callServerTool({name}) {
  return name.startsWith('panel_') ? {content:[], _meta:{'mimic/private':{}}} :
   {content:[], structuredContent:window.tooltipFixtureState};
 }
}
export class OpenAIExtensions {}
export function applyDocumentTheme() {}
export function applyHostStyleVariables() {}
`;
const codexBundle = await build({
 entryPoints: [new URL('panel.ts', import.meta.url).pathname], bundle: true, write: false, format: 'iife',
 plugins: [{name: 'tooltip-host', setup(plugin) {
  plugin.onResolve({filter: /^(@modelcontextprotocol\/ext-apps|@openai\/mcp-extensions\/app)$/}, () => ({path: 'sdk', namespace: 'fixture'}));
  plugin.onLoad({filter: /.*/, namespace: 'fixture'}, () => ({contents: codexHost, loader: 'js'}));
 }}]
});
const codex = packaged.replace(/<script>[\s\S]*<\/script><\/body>/, () =>
 '<script>' + codexBundle.outputFiles[0].text.replaceAll('</script', '<\\/script') + '</script></body>');
const server = createServer((req, res) => {
 res.setHeader('Content-Type', 'text/html');
 res.end(req.url === '/opencode' ? packaged : codex);
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const base = `http://127.0.0.1:${server.address().port}`;
const output = process.env.MIMIC_TOOLTIP_RENDER_DIR ?? '/private/tmp/MimicTooltip-20261115/web';
await mkdir(output, {recursive: true});

const title = 'Подготовить рабочую копию к длинному сценарию проверок Ёё · 🙂';
const nodes = [
 {id: 'rebase', step: 'rebase', value: '', askAtLaunch: false},
 {id: 'bootstrap', step: 'bootstrap', value: '', askAtLaunch: false}
];
const item = (id, title) => ({id, title, revision: 1, author: 'Fixture', appearance: {emoji: '⚡', tone: 'lavender'}, nodes, stars: 1, weekly: 1});
const state = {
 context: {checkoutId: '/fixture/mimic', branch: 'develop', sha: 'fixture', xcode: '', appleTarget: null, profileID: null, profileRevision: null},
 actions: [], tasks: [], runs: [], jenkinsConfigured: false, layout: {version: 1, revision: 1, rows: []},
 macroPreview: {
  entries: [item('active', title), item('ready', 'Проверить сборку')],
  pins: {ids: ['active', 'ready', 'missing'], revision: 1}, colors: {lavender: '#50477C'},
  checkout: '/fixture/mimic', branch: 'develop',
  run: {id: 'run', macroID: 'active', title, phase: 'working', nodes, step: 1}
 }
};

let browser;
try {
 browser = await chromium.launch({headless: true, executablePath: process.env.MIMIC_CHROME_EXECUTABLE});
 for (const [host, appearance, scheme, expected] of [
  ['codex', 'tileGrid', 'light', 'rgb(25, 27, 29)'],
  ['codex', 'tileGrid', 'dark', 'rgb(25, 27, 29)'],
  ['codex', 'windows95', 'light', 'rgb(255, 255, 225)'],
  ['codex', 'windowsXP', 'dark', 'rgb(255, 255, 225)'],
  ['opencode', 'tileGrid', 'dark', 'rgb(25, 27, 29)']
 ]) {
  const page = await browser.newPage({viewport: {width: 282, height: 620}, colorScheme: scheme, reducedMotion: 'reduce'});
  page.setDefaultTimeout(5000);
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.addInitScript(({host, appearance, state}) => {
   state.codexAppearance = {version: 1, selection: appearance, revision: 1};
   window.tooltipFixtureState = state;
   if (host === 'opencode') {
    window.mimicOpenCode = {
     async call(name) {
      return name.startsWith('panel_') ? {content: [], _meta: {'mimic/private': {}}} :
       {content: [], structuredContent: window.tooltipFixtureState};
     },
     onVisibility(callback) { window.tooltipFixtureVisibility = callback; callback(true); },
     async openLink() {}, async sendMessage() { return 'sent'; }
    };
   }
  }, {host, appearance, state});
  await page.goto(`${base}/${host}`);
  const macro = page.locator('.macro-preview:visible').first();
  const active = macro.locator('[data-macro-focus=active]');
  const ready = macro.locator('[data-macro-focus=ready]');
  const unavailable = macro.locator('[data-macro-focus=missing]');
  const bubble = page.locator('.mimic-tooltip:popover-open');
  await active.waitFor().catch(async error => {
   throw new Error(`${host}/${appearance}/${scheme}: ${errors.join('; ')}; ${(await page.locator('body').innerText()).slice(0, 450)}`, {cause: error});
  });
  const ordinary = page.locator('#ordinary-tooltip-fixture');
  await page.evaluate(() => {
   const button = document.createElement('button');
   button.id = 'ordinary-tooltip-fixture';
   button.textContent = 'Открыть экран';
   button.setAttribute('aria-label', 'Открыть экран');
   button.style.cssText = 'position:fixed;bottom:5px;right:5px;z-index:10000';
   document.body.append(button);
  });
  await ordinary.hover();
  await page.waitForTimeout(550);
  assert.equal(await bubble.count(), 0, 'visible button label does not create a tooltip');
  await ordinary.evaluate(node => node.remove());
  await active.hover();
  assert.equal(await bubble.count(), 0, 'initial hover is delayed');
  assert.equal(await active.evaluate(node => getComputedStyle(node).outlineStyle), 'solid');
  await bubble.waitFor();
  assert.equal(await bubble.textContent(), title + ' · Bootstrap · 2/2');
  assert.equal(await bubble.evaluate(node => getComputedStyle(node).backgroundColor), expected);
  const box = await bubble.boundingBox(), anchor = await active.boundingBox();
  assert(box.x >= 8 && box.x + box.width <= 274, 'long label stays inside the viewport');
  assert(box.y + box.height <= anchor.y || box.y >= anchor.y + anchor.height, 'bubble does not cover its trigger');
  await page.screenshot({path: `${output}/${host}-${appearance}-${scheme}.png`});
  await ready.hover();
  assert.equal(await bubble.count(), 1, 'next tooltip shares the warm hover window');
  assert.equal(await bubble.textContent(), 'Проверить сборку', 'adjacent help appears immediately');
  await unavailable.hover();
  assert.equal(await bubble.textContent(), 'Закреплённый макрос недоступен');
  assert.equal(await unavailable.getAttribute('aria-disabled'), 'true');
  assert.equal(await active.getAttribute('title'), null);
  assert.equal(await active.getAttribute('aria-label'), 'Управлять: ' + title);

  await active.evaluate(node => {
   const previous = document.createElement('button');
   previous.id = 'previous-tooltip-fixture';
   previous.style.position = 'absolute';
   node.before(previous);
   previous.focus();
  });
  await page.keyboard.press('Tab');
  assert(await active.evaluate(node => document.activeElement === node));
  assert.equal(await bubble.textContent(), title + ' · Bootstrap · 2/2');
  await page.keyboard.press('Escape');
  assert.equal(await bubble.count(), 0);
  assert(await active.evaluate(node => document.activeElement === node));

  await page.mouse.move(2, 2);
  assert.equal(await bubble.count(), 0, 'leaving the annotated control dismisses help');
  await active.hover();
  await bubble.waitFor();
  await page.evaluate(() => document.dispatchEvent(new Event('scroll')));
  assert.equal(await bubble.count(), 0);
  await page.mouse.move(2, 2);
  await active.hover();
  await page.evaluate(() => {
   window.tooltipFixtureState.macroPreview.run.phase = 'push';
   if (window.tooltipFixtureApp) window.tooltipFixtureApp.ontoolresult({structuredContent: window.tooltipFixtureState});
   else { window.tooltipFixtureVisibility(false); window.tooltipFixtureVisibility(true); }
  });
  await page.waitForFunction(() => document.querySelector('[data-macro-focus=active]')?.dataset.mimicTooltip?.endsWith('Подтвердить push'));
  await page.mouse.move(2, 2);
  await active.hover();
  await bubble.waitFor();
  assert.equal(await bubble.textContent(), title + ' · Подтвердить push');
  await active.click();
  assert.equal(await bubble.count(), 0);
  const run = macro.locator('.macro-preview-popover:popover-open');
  await run.waitFor();
  assert.equal(await run.locator('.macro-preview-run-progress .macro-preview-stage').count(), nodes.length);
  assert.equal(await run.locator('.macro-preview-run-progress [data-state=paused]').count(), 1);
  assert.equal(await run.locator('.macro-preview-action-row button').count(), 2);
  const popupBox = await run.boundingBox(), titleBox = await run.locator('h3').boundingBox();
  assert(titleBox.x - popupBox.x <= 14, 'run title uses the popover inset');
  assert(popupBox.x >= 0 && popupBox.x + popupBox.width <= 282, 'run actions fit the narrow viewport');
  assert.deepEqual(errors, []);
  await page.close();
 }
 console.log('PASS: Codex and OpenCode fixture hosts, four skins, narrow wrapping, warm hover, Tab/Escape, unavailable pins, updated macro stage and existing details');
} finally {
 await browser?.close();
 await new Promise(resolve => server.close(resolve));
}
