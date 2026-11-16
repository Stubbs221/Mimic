//
//  check-build-resources.mjs
//  Mimic
//
//  Created by Василий Маслов on 27.10.2026.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile, mkdir } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { build } from 'esbuild';
const { chromium } = createRequire(import.meta.url)(process.env.MIMIC_PLAYWRIGHT_MODULE ?? 'playwright');
const hostsOnly=process.argv.includes('--hosts-only');
const packaged = await readFile(new URL('../Sources/MimicMCP/Resources/panel.html', import.meta.url),'utf8');
const html = hostsOnly?await buildHostHTML(packaged):packaged;
const server = createServer((_, res) => { res.setHeader('Content-Type', 'text/html'); res.end(html); });
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const output = process.env.MIMIC_BUILD_CARD_EVIDENCE ?? '/private/tmp/MimicResourceReadiness-web'; await mkdir(output, { recursive: true });
const browser = await chromium.launch({ headless: true, executablePath: process.env.MIMIC_CHROME_EXECUTABLE });
try {
 if(hostsOnly)await verifyHosts(`http://127.0.0.1:${server.address().port}`);
 else {
 const page = await browser.newPage({ viewport: { width: 520, height: 1000 }, reducedMotion: 'reduce' });
 const errors = []; page.on('pageerror', e => errors.push(e.message));
 await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1&layout=all&data=empty`);
 await page.waitForFunction(() => !!window.mimicBuildFixture);
 const card = page.locator('[data-block="builds"]');
 const resources = (status, activity) => page.evaluate(async ([s, a]) => { await window.mimicBuildFixture.resources(s, a); }, [status, activity]);
 for (const width of [520, 360, 260]) for (const dark of [false, true]) {
  await page.setViewportSize({ width, height: 1000 }); await page.emulateMedia({ colorScheme: dark ? 'dark' : 'light' });
  await page.evaluate(mode => window.mimicBuildFixture.mode(mode), width === 520 ? 'full' : 'mini');
  await resources('missing');
  const restore = card.locator('[data-resource-restore]'); await restore.waitFor();
  assert(await restore.isEnabled());
  assert.equal(await card.locator('[data-build-action]').count(), 0);
  const bounds = await card.evaluate(card => {
   const r = card.getBoundingClientRect(); const controls = [...card.querySelectorAll('button,select')].filter(c => c.offsetParent !== null);
   return { height: r.height, overflow: card.scrollWidth > card.clientWidth + 1, escaped: controls.filter(c => { const b = c.getBoundingClientRect(); return b.right > r.right + 1 || b.bottom > r.bottom + 1; }).map(c => c.outerHTML) };
  });
  assert.equal(bounds.height, 160); assert(!bounds.overflow); assert.deepEqual(bounds.escaped, []);
  await card.screenshot({ path: `${output}/r1-${width}-${dark ? 'dark' : 'light'}.png` });
 }
 await card.locator('[data-resource-restore]').focus(); await card.locator('[data-resource-restore]').press('Enter');
 await card.locator('[data-resource-cancel]').waitFor();
 assert.equal((await page.evaluate(() => window.mimicBuildFixture.calls())).filter(c => c.operation === 'restoreResources').length, 1);
 assert(!await card.evaluate(c => c.classList.contains('expanded')));
 await card.locator('[data-resource-cancel]').click(); await card.locator('[data-resource-restore]').waitFor();
 await resources('missing', 'failed');
 assert(await card.getByRole('button', { name: 'Повтор', exact: true }).isVisible());
 assert(await card.getByRole('button', { name: 'Лог', exact: true }).isVisible());
 await resources('stale'); assert((await card.locator('.build-resource-reason').getAttribute('data-mimic-tooltip')).includes('26.10.03'));
 for (const state of ['unknown', 'modified']) { await resources(state); assert(await card.locator('[data-resource-restore]').isDisabled()); }
 await resources('ready'); assert(await card.locator('[data-build-action="run"]').isEnabled());
 assert.equal((await page.evaluate(() => window.mimicBuildFixture.calls())).filter(c => ['run', 'build', 'tests'].includes(c.operation)).length, 0, 'recovery never automatically builds');
 await page.evaluate(() => window.mimicBuildFixture.task('queued')); await resources('missing');
 assert(await card.locator('[data-build-cancel]').isVisible(), 'queued build keeps its cancel action if resources disappear');
 await page.evaluate(() => window.mimicBuildFixture.empty());
 assert.deepEqual(errors, []);
 console.log('PASS: R1 Mini/Full, direct keyboard recovery, cancel/retry/log, platform/version reason, protected local edits, equal heights, narrow widths, both themes, no automatic build');
 }
} finally { await browser.close(); server.close(); }

async function buildHostHTML(packaged){
 const panelPath=new URL('./panel.ts',import.meta.url).pathname;
 const sdk=`
 export class App {
  async connect(){}
  getHostContext(){return {};}
  getHostCapabilities(){return {};}
  async updateModelContext(){}
  async callServerTool({name,arguments:args}){return window.buildHostCall(name,args);}
 }
 export class OpenAIExtensions {}
 export function applyDocumentTheme(){}
 export function applyHostStyleVariables(){}
 `;
 const bundle=await build({entryPoints:[panelPath],bundle:true,write:false,format:'iife',plugins:[{name:'build-fixture-host',setup(api){
  api.onResolve({filter:/^(@modelcontextprotocol\/ext-apps|@openai\/mcp-extensions\/app)$/},()=>({path:'host',namespace:'fixture'}));
  api.onLoad({filter:/.*/,namespace:'fixture'},()=>({contents:sdk,loader:'js'}));
  api.onLoad({filter:/\/panel\.ts$/},async ({path})=>({
   contents:await readFile(path,'utf8')+'\nObject.assign(window,{buildHostData:{state:fixtureState,tool:fixtureTool,resource(value){fixtureBuildResources=value;return buildPanel.loadResources(true);}}});',
   loader:'ts',resolveDir:new URL('.',import.meta.url).pathname
  }));
 }}]});
 return packaged.slice(0,packaged.lastIndexOf('<script>'))+'<script>'+bundle.outputFiles[0].text.replaceAll('</script','<\\/script')+'</script></body></html>';
}

async function verifyHosts(url){
 const themes=[['light','tileGrid','light'],['dark','tileGrid','dark'],['win95','windows95','light'],['xp','windowsXP','light']];
 for(const host of ['codex','opencode'])for(const [name,appearance,colorScheme] of themes){
  const page=await browser.newPage({viewport:{width:360,height:1000},colorScheme,deviceScaleFactor:1,reducedMotion:'reduce'});
  const errors=[];page.on('pageerror',error=>errors.push(error.message));page.setDefaultTimeout(6500);
  try{
   await page.addInitScript(host=>{
    const calls=[];let initialized=false;
    const call=async(name,args)=>{
     while(!window.buildHostData)await new Promise(resolve=>setTimeout(resolve,5));
     const {state,tool}=window.buildHostData;
     if(!initialized){initialized=true;state.tasks=[];state.builds=[];state.runs=[];state.layout={version:1,revision:1,rows:[{id:crypto.randomUUID(),slots:['builds']}]};}
     calls.push({name,args});let value;
     if(name==='panel_poll_state')value={changed:true,revision:String(calls.length),state};
     else if(name==='get_state'||name==='open_panel')value=state;
     else if(name==='start_build_configuration'){
      value=await tool(name,args);
      if(value.status==='ready')value.result.cli.testTargets=args.scheme==='Another'?[]:[
       {name:'FixtureTests',testPlan:'Selected'}, {name:'CheckoutUnitTests',testPlan:'Selected'}
      ];
     }else value=await tool(name,args);
     return name.startsWith('panel_')?{content:[],_meta:{'mimic/private':structuredClone(value)}}:{content:[],structuredContent:structuredClone(value)};
    };
    window.buildHostCalls=calls;window.buildHostCall=call;
    if(host==='opencode')window.mimicOpenCode={call,sendMessage:async()=>'sent',openLink:async()=>{},onVisibility(callback){queueMicrotask(()=>callback(true));}};
   },host);
   await page.goto(`${url}/?appearance=${appearance}`);
   const card=page.locator('[data-block=builds]');
   const target=card.locator('select[data-build-field=testTarget]');
   const testAction=card.getByRole('button',{name:'Запустить тесты',exact:true});
   const fields=card.locator('.build-card-controls');
   const scene=(status,activity)=>page.evaluate(({status,activity})=>window.buildHostData.resource({
    blocking:status!=='ready',status,platform:'ios',title:'DemoAssets',resourceID:'assets',expectedVersion:'2.4',
    canRecover:['missing','stale'].includes(status),admitting:false,activity
   }),{status,activity});
   const checkCompact=async()=>{
    const geometry=await card.evaluate(node=>{
     const box=node.getBoundingClientRect(),controls=[...node.querySelectorAll('.build-card-controls button,.build-card-controls select')].filter(n=>n.offsetParent);
     const summary=node.querySelector('.block-summary'),bottom=Math.min(box.bottom-4,summary.getBoundingClientRect().bottom);
     const rect=n=>{const b=n.getBoundingClientRect();return [b.y-box.y,b.height,b.width,n.scrollWidth,n.clientWidth];};
     return {height:box.height,title:rect(node.querySelector('.block-title')),summary:rect(summary),controls:controls.map(n=>[n.tagName,n.dataset.buildField??n.textContent,rect(n)]),escaped:controls.filter(n=>{const b=n.getBoundingClientRect();return b.bottom>bottom+1||b.right>box.right+1||n.scrollWidth>n.clientWidth+1&&n.tagName==='BUTTON';}).map(n=>[n.textContent,rect(n)])};
    });
    assert.equal(geometry.height,160);assert.deepEqual(geometry.escaped,[],JSON.stringify(geometry));
   };
   await target.locator('option[value=CheckoutUnitTests]').waitFor({state:'attached'});
   await target.selectOption('CheckoutUnitTests');
   await card.screenshot({path:`${output}/${host}-${name}-mini-ready.png`});
   await checkCompact();
   await scene('missing');
   const add=card.getByRole('button',{name:'Добавить файлы',exact:true});
   await add.focus();assert(await add.evaluate(n=>n===document.activeElement));
   await checkCompact();
   await add.press('Enter');
   const stop=card.getByRole('button',{name:'Стоп',exact:true});await stop.waitFor();
   assert.equal(await fields.getAttribute('data-mode'),'mini');
   assert.equal(await card.getByRole('progressbar').getAttribute('aria-valuenow'),null);
   const [track,actions]=await Promise.all([card.getByRole('progressbar').boundingBox(),card.locator('.build-resource-actions').boundingBox()]);
   assert(actions.y-track.y-track.height>=8);
   const sizes=await card.locator('.build-resource-actions button').evaluateAll(nodes=>nodes.map(n=>n.getBoundingClientRect().width));
   assert.equal(sizes.length,2);assert(Math.abs(sizes[0]-sizes[1])<1);
   await checkCompact();
   await card.screenshot({path:`${output}/${host}-${name}-mini-resources.png`});
   await stop.click();await add.waitFor();
   const sent=await page.evaluate(()=>window.buildHostCalls.filter(x=>x.name==='panel_build_control').map(x=>x.args.operation));
   assert.equal(sent.filter(x=>x==='restoreResources').length,1);
   assert(!sent.some(x=>['build','run','tests'].includes(x)));
   await page.setViewportSize({width:560,height:1000});
   await page.waitForFunction(()=>document.querySelector('.build-card-controls').dataset.mode==='full');
   await scene('stale');
   assert(await card.getByRole('button',{name:'Обновить файлы',exact:true}).isEnabled());
   await checkCompact();
   await scene('missing',{id:'failed-fixture',status:'failed',canCancel:false,phase:'fixture',startedAt:Date.now()-74000,finishedAt:Date.now(),error:'Подробности в логе'});
   const reason=card.getByText('Файлы не готовы',{exact:true});await reason.waitFor();
   const end=await card.getByRole('button',{name:'Повтор',exact:true}).boundingBox();
   const first=await reason.boundingBox();assert(end.y-first.y-first.height>=7.5,JSON.stringify({reason:first,action:end}));
   await checkCompact();
   await card.screenshot({path:`${output}/${host}-${name}-full-failed.png`});
   await scene('ready');assert.equal(await target.inputValue(),'CheckoutUnitTests');
   await card.locator('.block-title').click();
   await card.getByRole('tab',{name:'Тесты',exact:true}).click();
   const scheme=card.locator('[data-build-field=scheme]');
   await scheme.selectOption('Another');
   await card.getByText('В выбранной схеме нет доступных тестовых таргетов.',{exact:true}).waitFor();
   assert(await testAction.isDisabled());assert(await target.isDisabled());
   await scene('modified');assert(await card.getByRole('button',{name:'Подготовить',exact:true}).isDisabled());
   await scene('ready');await scheme.selectOption('Fixture');
   await target.locator('option[value=CheckoutUnitTests]').waitFor({state:'attached'});
   await target.selectOption('CheckoutUnitTests');
   await card.screenshot({path:`${output}/${host}-${name}-extended-tests.png`});
   await card.locator('.block-title').click();
   await testAction.press('Enter');
   await page.waitForFunction(()=>window.buildHostCalls.some(x=>x.args?.operation==='tests'));
   const launched=await page.evaluate(()=>window.buildHostCalls.filter(x=>x.args?.operation==='tests').map(x=>x.args));
   assert.equal(launched.length,1);assert.equal(launched[0].parameters.testTarget,'CheckoutUnitTests');assert.deepEqual(launched[0].parameters.testIdentifiers,[]);
   assert.deepEqual(errors,[]);
   console.log(`PASS build resources and target selection ${host} ${name} / 100%`);
  }finally{await page.close();}
 }
}
