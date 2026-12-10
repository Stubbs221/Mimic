// Created by Василий Маслов on 06.10.2026.
import assert from 'node:assert/strict';
import {panelCommand} from './check-chrome-helpers.mjs';
import {readFile} from 'node:fs/promises';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';
const require=createRequire(import.meta.url),{chromium}=require(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const html=await readFile(new URL('../Sources/MimicMCP/Resources/panel.html',import.meta.url));
const server=createServer((_,reply)=>{reply.setHeader('Content-Type','text/html');reply.end(html);});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});
const url=`http://127.0.0.1:${server.address().port}/?preview=1`,errors=[];
try{
 const page=await browser.newPage({viewport:{width:520,height:1050}});page.on('pageerror',e=>errors.push(e.message));
 const card=kind=>page.locator(`.panel-block[data-block="${kind}"]`),grid=page.locator('.panel-grid');
 const mini=kind=>card(kind).evaluate(n=>n.classList.contains('mini'));
 const revision=()=>grid.getAttribute('data-layout-revision');
 async function load(query=''){await page.goto(url+query);await card('bootstrap').waitFor();await page.waitForTimeout(250);}
 async function lift(kind){const node=await card(kind).evaluate(n=>({x:n.offsetLeft,y:n.offsetTop,width:n.offsetWidth,height:n.offsetHeight})),bounds=await grid.boundingBox();const pointer={x:bounds.x+node.x+40,y:bounds.y+node.y+28},anchor={x:40/node.width,y:28/node.height};await page.mouse.move(pointer.x,pointer.y);await page.mouse.down();await page.mouse.move(pointer.x+5,pointer.y);assert.equal(await page.locator('[data-drag-active]').count(),1);return{pointer,anchor};}
 async function cancel(){await page.keyboard.press('Escape');await page.mouse.up();await page.waitForTimeout(180);}
 async function moveInGrid(x,y){const box=await grid.boundingBox();const point={x:box.x+box.width*x,y:box.y+y};await page.mouse.move(point.x,point.y);return point;}
 async function pointerAnchored(kind,point,anchor){const box=await card(kind).boundingBox();assert(Math.abs(box.x+box.width*anchor.x-point.x)<2,'horizontal anchor follows pointer through morph');assert(Math.abs(box.y+box.height*anchor.y-point.y)<2,'vertical anchor follows pointer through morph');}
 async function bootstrapGap(){
  return card('bootstrap').evaluate(node=>node.offsetTop+node.offsetHeight+6);
 }
 async function expectSize(kind,mini){
  await page.waitForFunction(({kind,mini})=>document.querySelector('[data-block="'+kind+'"]').classList.contains('mini')===mini,{kind,mini});
 }
 await load();await card('bootstrap').evaluate(n=>window.resizeCardIdentity=n);
 const gap=await bootstrapGap(),grabbed=await lift('bootstrap'),right=await moveInGrid(.95,gap);
 await expectSize('bootstrap',true);await pointerAnchored('bootstrap',right,grabbed.anchor);
 assert(await card('bootstrap').evaluate(n=>n===window.resizeCardIdentity));
 const center=await moveInGrid(.5,gap);
 await expectSize('bootstrap',false);await pointerAnchored('bootstrap',center,grabbed.anchor);
 await page.mouse.move(0,300);await page.mouse.up();await page.waitForTimeout(180);
 assert.equal(await revision(),'0');assert(!await mini('bootstrap'));

 // Releasing before the next animation frame still resolves and saves the drop.
 await load();const quickGap=await bootstrapGap();
 await lift('bootstrap');await moveInGrid(.95,quickGap);await page.mouse.up();
 await page.waitForFunction(()=>document.querySelector('.panel-grid').dataset.layoutRevision==='1');
 assert(await mini('bootstrap'));assert.equal(await card('bootstrap').evaluate(n=>n.style.gridColumn),'2');
 await panelCommand(page,'Обновить');await page.waitForTimeout(100);assert(await mini('bootstrap'));assert.equal(await revision(),'1');

 await load();const growGap=await bootstrapGap();
 await lift('builds');await moveInGrid(.5,growGap);await page.mouse.up();
 await page.waitForFunction(()=>document.querySelector('.panel-grid').dataset.layoutRevision==='1');
 assert(!await mini('builds'),'a Mini becomes Full at the centre of a row boundary');
 assert(await mini('utils'),'the original neighbour stays Mini');

 await load();await panelCommand(page,'Настроить панель');const draftGap=await bootstrapGap();
 await lift('bootstrap');await moveInGrid(.05,draftGap);await page.mouse.up();
 await expectSize('bootstrap',true);assert.equal(await revision(),'0');
 await page.getByRole('button',{name:'Отмена',exact:true}).click();assert(!await mini('bootstrap'));
 for(const failure of ['failed','conflict']){
  await load('&dragSaveFailure='+failure);const gap=await bootstrapGap();
  await lift('bootstrap');await moveInGrid(.95,gap);await page.mouse.up();await page.waitForTimeout(280);
  assert(!await mini('bootstrap'));assert.equal(await revision(),failure==='conflict'?'1':'0');
 }
 for(const width of [360,440,480,520]){
  await page.setViewportSize({width,height:1050});await page.emulateMedia({reducedMotion:'reduce',colorScheme:width===440?'dark':'light'});
  await load();const box=await grid.boundingBox(),gap=await bootstrapGap();
  await lift('bootstrap');await moveInGrid(.95,gap);await expectSize('bootstrap',true);
  const shrunk=await card('bootstrap').boundingBox();
  assert(Math.abs(shrunk.width-(width<480?box.width:(box.width-12)/2))<1);await cancel();
 }
 assert.deepEqual(errors,[]);
 console.log('PASS: immediate resize/reverse, pointer anchor, fast release, both sizes, draft, failed save/conflict, narrow panel and Reduce Motion');
}finally{await browser.close();server.close();}
