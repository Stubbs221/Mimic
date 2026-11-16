// Created by Василий Маслов on 07.10.2026.
import assert from 'node:assert/strict';
import {readFile,mkdir} from 'node:fs/promises';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';
import {build} from 'esbuild';
const compiled=await build({entryPoints:[new URL('./tools.ts',import.meta.url).pathname],bundle:true,write:false,format:'esm',platform:'node'});
const {validateFavorites,toolTask}=await import('data:text/javascript;base64,'+Buffer.from(compiled.outputFiles[0].text).toString('base64'));
assert.deepEqual(validateFavorites({revision:1,favorites:[]}).favorites,['generation','localization','format']);assert.throws(()=>validateFavorites({revision:1,favorites:['format','format']}));
const sample={id:'finished',toolID:'format',status:'succeeded',createdAt:'2026-10-07T01:00:00Z',context:{checkoutId:'/fixture'}};
assert.equal(toolTask([sample,{...sample,id:'running',status:'running'},{...sample,id:'preview',status:'running',isPreview:true}],'format','/fixture').id,'running');
const require=createRequire(import.meta.url),{chromium}=require(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const html=await readFile(new URL('../Sources/MimicMCP/Resources/panel.html',import.meta.url));
const server=createServer((_,response)=>{response.setHeader('Content-Type','text/html');response.end(html);});await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const output='/private/tmp/Mimic-tools-web';await mkdir(output,{recursive:true});let browser;
try{
 browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});
 const page=await browser.newPage({viewport:{width:520,height:1100}}),errors=[];page.on('pageerror',error=>errors.push(error.message));
 await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1`);await page.waitForFunction(()=>!!window.mimicToolsFixture);
 const card=page.locator('.panel-block[data-block="utils"]'),summary=card.locator(':scope > .block-summary'),mode=value=>page.evaluate(value=>window.mimicToolsFixture.mode(value),value);
 const context=await page.evaluate(()=>window.mimicToolsFixture.context());
 async function checkGeometry(count,scale=1){
  const geometry=await card.evaluate(card=>({box:card.getBoundingClientRect().toJSON(),rows:[...card.querySelectorAll('.tools-list>.tools-compact-row')].map(node=>({box:node.getBoundingClientRect().toJSON(),scroll:node.scrollWidth,client:node.clientWidth,icon:node.querySelector('.tools-icon').getBoundingClientRect().toJSON(),glyph:parseFloat(getComputedStyle(node.querySelector('.tools-icon'),'::before').width),action:node.querySelector('.tools-compact-action').getBoundingClientRect().toJSON(),radius:parseFloat(getComputedStyle(node.querySelector('.tools-compact-action')).borderRadius)}))}));
  assert.equal(geometry.rows.length,count);assert.equal(Math.round(geometry.box.height),160*scale);
  for(const [index,row]of geometry.rows.entries()){
   const near=(a,b)=>assert(Math.abs(a-b)<1,`${a} != ${b}`);
   near(row.box.height,32*scale);near(row.box.x-geometry.box.x,10*scale);near(geometry.box.right-row.box.right,10*scale);
   near(row.box.y-geometry.box.y,(46+index*36)*scale);assert(row.scroll<=row.client+1);
   near(row.icon.width,20*scale);near(row.icon.height,20*scale);near(row.glyph,16*scale);
   near(row.action.height,28*scale);near(row.action.y-row.box.y,2*scale);near(row.box.right-row.action.right,2*scale);near(row.radius,6*scale);
  }
  if(count===3)assert(Math.abs(geometry.box.bottom-geometry.rows.at(-1).box.bottom-10*scale)<1);
 }
 // The same production renderer sees ordinary and worst profile values at 100%.
 for(const width of [320,440,520,560])for(const colorScheme of ['light','dark']){
  await page.setViewportSize({width,height:1300});await page.emulateMedia({colorScheme,reducedMotion:'reduce'});
  await page.waitForTimeout(70);
  for(const size of ['mini','full'])for(const count of [1,2,3]){
   await page.evaluate(count=>window.mimicToolsFixture.favorites(['generation','localization','format'].slice(0,count)),count);await mode(size);
   await checkGeometry(count,1);assert(await card.evaluate(node=>node.scrollWidth<=node.clientWidth+1));
   if(count===3)await card.screenshot({path:`${output}/A-${width}-${colorScheme}-${size}.png`});
  }
 }
 await page.evaluate(()=>{document.documentElement.style.fontSize='';});await page.waitForTimeout(70);await page.setViewportSize({width:560,height:1100});await mode('mini');
 const popup=page.locator('.tools-popover'),action=id=>summary.locator(`[data-compact-run="${id}"]`);
 await action('generation').focus();await page.keyboard.press('Enter');await popup.waitFor({state:'visible'});
 assert.equal((await page.evaluate(()=>window.mimicToolsFixture.current())).expanded,null);
 let compactInput=popup.locator('input[type=text]');await compactInput.fill('InfrastructureDependencyRegistryConfiguration');await compactInput.focus();await compactInput.evaluate(n=>window.retainedToolField=n);
 for(const appearance of ['windows95','windowsXP','tileGrid']){
  await page.evaluate(value=>window.mimicToolsFixture.appearance(value),appearance);await page.waitForTimeout(70);
  assert.equal(await compactInput.inputValue(),'InfrastructureDependencyRegistryConfiguration');assert(await compactInput.evaluate(n=>n===window.retainedToolField&&document.activeElement===n));
 }
 await page.keyboard.press('Escape');await popup.waitFor({state:'hidden'});assert(await action('generation').evaluate(n=>document.activeElement===n));
 await action('generation').click();await popup.waitFor({state:'visible'});assert.equal(await compactInput.inputValue(),'InfrastructureDependencyRegistryConfiguration');
 await popup.getByRole('button',{name:'Проверить будущие файлы',exact:true}).click();await page.waitForFunction(()=>document.querySelector('.tools-popover .preview-files')?.textContent?.includes('Sources/Fixture.swift'));
 await popup.getByRole('button',{name:'Создать файлы',exact:true}).click();assert.equal((await page.evaluate(()=>window.mimicToolsFixture.current())).expanded,null);
 await page.keyboard.press('Escape');await popup.waitFor({state:'hidden'});
 await page.evaluate(task=>window.mimicToolsFixture.tasks([task]),{...sample,id:'active-preview',toolID:'generation',isPreview:true,status:'running',context,canCancel:true});assert(await action('generation').isEnabled());await action('generation').click();await page.waitForFunction(()=>document.querySelector('[data-compact-run=generation]')?.textContent?.includes('Проверить'));
 // Direct commands keep the card compact, reject repeated admission and cancel the exact task.
 await page.evaluate(()=>window.mimicToolsFixture.tasks([]));await action('format').click();
 await page.waitForFunction(()=>document.querySelector('[data-compact-run=format]')?.textContent?.includes('Остановить'));
 assert.equal((await page.evaluate(()=>window.mimicToolsFixture.current())).expanded,null);
 await action('format').click();await page.waitForFunction(()=>document.querySelector('[data-compact-run=format]')?.textContent?.includes('Запустить'));
 await page.evaluate(()=>window.mimicToolsFixture.unavailable(['fixture-protoc']));await action('localization').click();await popup.waitFor({state:'visible'});
 await page.waitForFunction(()=>document.querySelector('.tools-popover .tools-readiness')?.textContent?.includes('fixture-protoc'));
 assert(await popup.getByRole('button',{name:'Запустить',exact:true}).isDisabled());await page.keyboard.press('Escape');await page.evaluate(()=>window.mimicToolsFixture.unavailable([]));
 for(const status of ['queued','running','succeeded','failed','cancelled','interrupted']){
  await page.evaluate(task=>window.mimicToolsFixture.tasks([task]),{...sample,context,status,canCancel:['queued','running'].includes(status)});
  await checkGeometry(3);assert.equal(await action('format').locator('.tools-state').getAttribute('data-status'),status);
 }
 await action('format').click();await popup.waitFor({state:'visible'});assert.equal((await page.evaluate(()=>window.mimicToolsFixture.current())).expanded,null);await page.keyboard.press('Escape');
 await page.evaluate(()=>{window.mimicToolsFixture.tasks([]);window.mimicToolsFixture.labels({toolTitles:{generation:'Генератор инфраструктурных UI-компонентов',localization:'Синхронизация локализаций для приложения',format:'SwiftFormat'}});});
 await checkGeometry(3);await card.screenshot({path:output+'/A-worst.png'});await page.evaluate(()=>window.mimicToolsFixture.labels({}));
 // Cleanup always opens its scope and explicit execution control, never runs from a label press.
 await page.evaluate(()=>window.mimicToolsFixture.favorites(['fullCleanup','derivedDataCleanup','localization']));
 await action('derivedDataCleanup').click();await popup.waitFor({state:'visible'});assert(await popup.locator('.tools-effects').isVisible());await page.keyboard.press('Escape');
 await page.evaluate(()=>window.mimicToolsFixture.favorites(['generation','localization','format']));
 // Catalog is independently usable from Mini and stays in a popover.
 await summary.locator('.tools-catalog-trigger').click();await popup.waitFor({state:'visible'});assert.equal(await popup.locator('.tools-catalog-row').count(),6);await page.keyboard.press('Escape');
 await mode('expanded');assert.equal(await card.locator('.tools-catalog-row').count(),6);assert(await card.locator('[data-pin="proto"]').isDisabled());
 await card.locator('[data-pin="localization"]').click();await card.locator('[data-pin="proto"]').click();assert.deepEqual((await page.evaluate(()=>window.mimicToolsFixture.current())).favorites,['generation','format','proto']);
 await card.locator('[data-tool="proto"] [data-direction="up"]').click();assert.deepEqual((await page.evaluate(()=>window.mimicToolsFixture.current())).favorites,['generation','proto','format']);
 await card.locator('[data-tool="generation"] .tools-catalog-open').click();let input=card.locator('input[type="text"]');await input.fill('InfrastructureDependencyRegistryConfiguration');await input.focus();
 await page.evaluate(()=>window.mimicToolsFixture.tasks([]));assert.equal(await input.inputValue(),'InfrastructureDependencyRegistryConfiguration');assert(await input.evaluate(node=>document.activeElement===node));
 await card.getByRole('tab',{name:'Модуль',exact:true}).click();await input.fill('Gallery');await card.getByRole('tab',{name:'UI-компонент',exact:true}).click();assert.equal(await input.inputValue(),'InfrastructureDependencyRegistryConfiguration');
 await card.getByRole('button',{name:'Проверить будущие файлы',exact:true}).click();await page.waitForFunction(()=>document.querySelector('.panel-block[data-block="utils"] .preview-files')?.textContent?.includes('Sources/Fixture.swift'));
 assert.equal((await page.evaluate(()=>window.mimicToolsFixture.current())).selectedTool,'generation');await card.screenshot({path:output+'/generation.png'});
 await card.getByRole('button',{name:'Создать файлы',exact:true}).click();assert.equal((await page.evaluate(()=>window.mimicToolsFixture.current())).selectedTool,'generation');
 await card.locator('.tools-back').click();await card.locator('[data-tool="format"] .tools-catalog-open').click();await card.getByRole('button',{name:'Запустить',exact:true}).click();assert(await card.getByRole('button',{name:'Запустить',exact:true}).isDisabled());assert.equal((await page.evaluate(()=>window.mimicToolsFixture.current())).selectedTool,'format');
 await card.locator('[data-action="tool-cancel"]').click();assert(await card.getByRole('button',{name:'Запустить',exact:true}).isEnabled());
 await page.evaluate(()=>window.mimicToolsFixture.unavailable(['protoc']));await page.waitForFunction(()=>document.querySelector('.tools-readiness')?.textContent?.includes('protoc'));assert(await card.getByRole('button',{name:'Запустить',exact:true}).isDisabled());
 await page.evaluate(()=>window.mimicToolsFixture.unavailable([]));await card.locator('.tools-back').click();await page.evaluate(()=>window.mimicToolsFixture.favorites(['format']));await card.locator('[data-pin="format"]').click();assert.deepEqual((await page.evaluate(()=>window.mimicToolsFixture.current())).favorites,['generation','localization','format']);
 await card.screenshot({path:output+'/catalog.png'});await card.locator('[data-tool="fullCleanup"] .tools-catalog-open').click();await card.screenshot({path:output+'/cleanup.png'});assert.deepEqual(errors,[]);
 await page.evaluate(()=>window.mimicToolsFixture.labels({toolTitles:{generation:'Team Generator'},generatorTitles:{module:'Team Module'},toolDescriptions:{generation:'Team templates'},generatorDescriptions:{module:'Team module architecture'}}));
 await mode('full');assert.equal(await summary.locator('[data-tool="generation"] .tools-name').innerText(),'Team Generator');
 await mode('expanded');assert.equal(await card.locator('[data-tool="generation"] strong').innerText(),'Team Generator');
 await card.locator('[data-tool="generation"] .tools-catalog-open').click();assert.equal(await card.locator('h3').innerText(),'Team Generator');assert.equal(await card.getByRole('tab',{name:'Team Module',exact:true}).count(),1);await card.getByRole('tab',{name:'Team Module',exact:true}).click();assert((await card.locator('.action-form').innerText()).includes('Team module architecture'));
 await page.evaluate(()=>window.mimicToolsFixture.labels({}));assert.equal(await card.getByRole('tab',{name:'Модуль',exact:true}).count(),1);assert(!(await card.innerText()).includes('Team Generator'));
 await page.evaluate(()=>window.mimicChromeFixture.update({interface:null,actions:[]}));await mode('full');assert(!(await card.innerText()).includes('Team Module'));assert(await summary.locator('.tools-empty').isVisible());
 await page.evaluate(()=>window.mimicChromeFixture.update({context:null,needsBinding:true}));await mode('mini');assert(await summary.locator('.tools-empty').isVisible());assert(await summary.getByRole('button',{name:'Подключить проект чата',exact:true}).isEnabled());
 console.log('PASS: approved A geometry at 100%, compact preview/create/run/cancel, anchored catalog/forms, focus and drafts across skins, errors/readiness, long data and existing Extended contracts.');
}finally{await browser?.close();server.close();}
