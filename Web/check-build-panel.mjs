// Created by Василий Маслов on 09.10.2026.
import assert from 'node:assert/strict';
import {readFile,mkdir} from 'node:fs/promises';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';
const {chromium}=createRequire(import.meta.url)(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const html=await readFile(new URL('../Sources/MimicMCP/Resources/panel.html',import.meta.url));
const server=createServer((_,response)=>{response.setHeader('Content-Type','text/html');response.end(html);});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const output='/private/tmp/Mimic-build-card-acceptance-20261023';await mkdir(output,{recursive:true});
const browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});
try{
 const page=await browser.newPage({viewport:{width:520,height:1100},reducedMotion:'reduce'});
 const errors=[];page.on('pageerror',error=>errors.push(error.message));
 await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1&layout=all&data=empty`);
 await page.waitForFunction(()=>!!window.mimicBuildFixture);
 const card=page.locator('[data-block="builds"]');
 const mode=mode=>page.evaluate(mode=>window.mimicBuildFixture.mode(mode),mode);
 const task=(status,stage='compilation',count=null)=>page.evaluate(([status,stage,count])=>window.mimicBuildFixture.task(status,stage,count),[status,stage,count]);
 const fit=async()=>{
  const result=await card.evaluate(card=>{
   const bounds=card.getBoundingClientRect(),controls=[...card.querySelectorAll('[data-build-action],[data-build-cancel],[role=progressbar],select')].filter(n=>n.offsetParent!==null);
   const scale=Number(getComputedStyle(document.documentElement).getPropertyValue('--bootstrap-text-scale')||1);
   return{height:card.offsetHeight,expected:160*scale,escaped:controls.filter(n=>{const r=n.getBoundingClientRect();return r.bottom>bounds.bottom+1||r.top<bounds.top-1||r.right>bounds.right+1||r.left<bounds.left-1;}).map(n=>n.outerHTML),
    clipped:controls.filter(n=>n.matches('[data-build-action]')&&(n.scrollWidth>n.clientWidth+1||n.scrollHeight>n.clientHeight+1)).map(n=>n.textContent)};
  });assert(Math.abs(result.height-result.expected)<1,JSON.stringify(result));assert.deepEqual(result.escaped,[]);assert.deepEqual(result.clipped,[]);
 };
 await mode('mini');await page.waitForFunction(()=>window.mimicBuildFixture.draft().testTarget==='FixtureTests');
 await card.locator('[data-parameters]').click();
 const settings=page.getByRole('dialog',{name:'Параметры запуска'});
 assert(await settings.getByRole('button',{name:'Собрать и запустить',exact:true}).isVisible());
 assert.equal(await settings.getByRole('button',{name:'Собрать',exact:true}).count(),0);
 await settings.press('Escape');
 assert.equal(await card.getByRole('searchbox').count(),0);assert.equal(await card.locator('[data-catalogue-load]').count(),0);
 assert.equal(await card.locator('select[data-build-field=testTarget]').inputValue(),'FixtureTests');
 await card.locator('[data-build-action=tests]').evaluate(b=>{b.click();b.click();});
 await page.waitForFunction(()=>window.mimicBuildFixture.calls().length===1);
 const call=(await page.evaluate(()=>window.mimicBuildFixture.calls()))[0];assert.equal(call.operation,'tests');assert.equal(call.parameters.testTarget,'FixtureTests');assert.deepEqual(call.parameters.testIdentifiers,[]);assert.equal(call.parameters.backend,'cli');
 await task('running','compilation');assert(!await card.locator('[data-build-action=tests]').isVisible());assert(await card.getByRole('progressbar').isVisible());await fit();
 await task('succeeded');assert(await card.getByRole('progressbar').isVisible());await card.locator('[data-build-action=tests]').waitFor({state:'visible',timeout:7000});assert(!await card.getByRole('progressbar').isVisible());
 await task('failed');assert(await card.getByRole('progressbar').isVisible());assert(!await card.locator('[data-build-action=tests]').isVisible());
 await card.getByRole('button',{name:'Скрыть статус',exact:true}).press('Enter');
 await card.locator('[data-build-action=tests]').waitFor({state:'visible'});
 assert(!await card.getByRole('progressbar').isVisible());
 await page.evaluate(()=>window.mimicBuildFixture.empty());await mode('full');await card.locator('[data-build-action=tests]').click();await task('running','installation',1);
 assert.equal(await card.getByRole('progressbar').getAttribute('aria-valuenow'),'33');
 const widths=await card.evaluate(card=>({bar:card.querySelector('[role=progressbar]').getBoundingClientRect().width,content:card.querySelector('.build-card-controls').getBoundingClientRect().width}));assert(widths.bar<=widths.content/2+0.5,JSON.stringify(widths));
 await card.locator('[data-build-cancel]').click();await page.waitForTimeout(100);assert(await card.locator('[data-build-action=tests]').isVisible());
 for(const width of [560,520,360,260])for(const theme of ['light','dark']){
  await page.setViewportSize({width,height:1100});await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'});await mode(width>=520?'full':'mini');
  for(const status of ['succeeded','running','cancelled']){await task(status,'compilation');await fit();}
  await page.evaluate(()=>window.mimicBuildFixture.empty());
  assert.deepEqual(await card.locator('[data-build-action]').allTextContents(),['Запустить тесты','Сборка и запуск']);
  await fit();
  assert(!await card.evaluate(n=>n.scrollWidth>n.clientWidth+1));await card.screenshot({path:output+`/B-${width}-${theme}.png`});
 }
 await page.setViewportSize({width:520,height:1100});await mode('full');await task('running');await fit();
 await page.evaluate(()=>window.mimicBuildFixture.empty());
 await card.getByRole('button',{name:'Сборка и запуск',exact:true}).click();
 await page.waitForFunction(()=>window.mimicBuildFixture.calls().at(-1)?.operation==='run');
 await page.evaluate(()=>window.mimicBuildFixture.empty());
 await mode('extended');assert.equal(await card.getByRole('tab').count(),3);
 await card.getByRole('tab',{name:'Сборка',exact:true}).click();
 await card.getByRole('button',{name:'Собрать',exact:true}).click();
 await page.waitForFunction(()=>window.mimicBuildFixture.calls().at(-1)?.operation==='build');
 await page.evaluate(()=>window.mimicBuildFixture.empty());
 await card.getByRole('tab',{name:'Тесты',exact:true}).click();assert.equal(await card.getByRole('searchbox').count(),0);assert.equal(await card.locator('textarea').count(),0);assert(await card.getByText('Окружение',{exact:true}).isVisible());
 await page.screenshot({path:output+'/B-extended.png'});assert.deepEqual(errors,[]);console.log(JSON.stringify({passed:true,cases:'target launch, states, failure acknowledgement, progress width, four widths and both B themes at 100%',screenshots:output}));
}finally{await browser.close();server.close();}
