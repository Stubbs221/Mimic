//
//  check-simulator-connection-ui.mjs
//  MimicPanel
//
//  Created by Василий Маслов on 29.10.2026.
import assert from 'node:assert/strict';
import {readFile,mkdir} from 'node:fs/promises';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';
import {build} from 'esbuild';
const require=createRequire(import.meta.url),{chromium}=require(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const hostsOnly=process.argv.includes('--hosts-only');
const packaged=await readFile(new URL('../Sources/MimicMCP/Resources/panel.html',import.meta.url),'utf8');
const html=hostsOnly?await buildHostHTML(packaged):packaged;
const server=createServer((_request,reply)=>{reply.setHeader('Content-Type','text/html');reply.end(html);});await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});
const artifacts=process.env.MIMIC_SIMULATOR_ARTIFACTS;
try{
 if(hostsOnly)await verifyHostRecovery();
 else{
 for(const width of [360,720])for(const theme of ['light','dark']){
  const page=await browser.newPage({viewport:{width,height:1000},colorScheme:theme});const errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1&data=empty&uiTheme=${theme}&layout=${width===720?'all':'standard'}`);
  const tile=page.locator('[data-block="simulators"]');await tile.locator('.sim-compact-device option').nth(1).waitFor({state:'attached'});
  assert.equal(await page.locator('.panel-block .block-title[title]').count(),0,'Panel headings have no native drag tooltip');
  assert.equal(await page.locator('.simulator-v2').getAttribute('data-connected'),'false');
  const height=await tile.evaluate(e=>e.getBoundingClientRect().height);assert(Math.abs(height-160)<1,`Compact height ${width}/${theme}: ${height}`);
  await tile.locator('.block-title').click();await page.locator('.simulator-image').waitFor({state:'visible'});
  await page.waitForFunction(()=>document.querySelector('.simulator-v2')?.dataset.connectionPhase==='viewing');
  assert.equal(await tile.locator('.sim-diagnostics,.sim-sources').count(),0,'Development controls are absent from the regular panel');
  assert.equal(await tile.locator('.sim-state').textContent(),'Подключён');
  await page.getByRole('button',{name:'Home',exact:true}).click();
  const screen=page.locator('.sim-surface');
  await page.waitForFunction(()=>document.querySelector('.simulator-v2')?.dataset.hidReady==='true');
  await screen.click();
  await page.waitForFunction(()=>window.mimicSimulatorFixture.inputEvents().some(e=>e.phase==='up'));
  assert.equal(await page.locator('.simulator-v2').getAttribute('data-hid-failure'),null,'Native event keys remain valid after a revision-bearing grant');
  // Short side panels scroll the card instead of reducing the screen to tiny targets.
  await page.setViewportSize({width,height:600});
  await page.waitForFunction(()=>{const height=document.querySelector('.sim-surface').clientHeight;return height>=290&&height<innerHeight;});
  const before=await tile.boundingBox();await screen.hover();await page.waitForTimeout(250);const after=await tile.boundingBox();
  assert(Math.abs(before.width-after.width)<1,'Hover must not zoom an interactive simulator card');
  assert(['none','1'].includes(await tile.evaluate(e=>getComputedStyle(e).scale)));
  await page.evaluate(()=>window.mimicSimulatorFixture.setBusy(true));
  await page.waitForFunction(()=>document.querySelector('.sim-surface').getAttribute('aria-disabled')==='true');
  assert.equal(await screen.evaluate(e=>getComputedStyle(e).cursor),'default','Blocked input is not an endless busy cursor');
  await page.evaluate(()=>window.mimicSimulatorFixture.setBusy(false));
  await page.setViewportSize({width,height:1000});
  if(artifacts){await mkdir(artifacts,{recursive:true});await tile.screenshot({path:`${artifacts}/connected-${width}-${theme}.png`});}
  await tile.locator('.block-title').click();
  await tile.locator('.block-title').click();await tile.locator('.simulator-image').waitFor({state:'visible'});
  assert.equal(await page.evaluate(()=>window.mimicSimulatorFixture.calls().filter(op=>op==='simulator_ui_attach').length),1,'Reopening keeps the viewer');
  await tile.locator('.sim-menu>summary').press('Enter');
  await tile.getByRole('button',{name:'Отключить',exact:true}).click();
  await page.waitForFunction(()=>document.querySelector('.simulator-v2')?.dataset.connected==='false');
  await tile.locator('.block-title').click();
  await tile.locator('.retro-sim-watch').click();await tile.locator('.simulator-image').waitFor({state:'visible'});
  assert.equal(await tile.evaluate(e=>e.classList.contains('expanded')),false,'The compact action shows a screen directly');
  await tile.locator('.retro-sim-stop').click();await tile.locator('.simulator-image').waitFor({state:'hidden'});
  await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1&simDevices=two&data=empty&uiTheme=${theme}`);
  const title=tile.locator('.block-title');
  await title.click();
  const deviceRows=tile.locator('.sim-choice');
  await deviceRows.nth(1).waitFor();
  await title.hover();
  assert.equal(await title.getAttribute('title'),null,'Reparenting the heading into the viewer does not add a tooltip');
  assert.equal(await title.evaluate(node=>getComputedStyle(node).backgroundColor),'rgba(0, 0, 0, 0)','Hover retains the heading background');
  const first=await deviceRows.first().boundingBox(),second=await deviceRows.nth(1).boundingBox();
  assert.ok(second.y-first.y-first.height>=3.5,'The two rounded device rows have a visible 4 px gap');
  assert.equal(await page.evaluate(()=>window.mimicSimulatorFixture.calls().includes('simulator_ui_attach')),false,'Multiple devices require a choice');
  await page.evaluate(()=>window.mimicSimulatorFixture.delivery({native:{version:'1.10.0',build:'204'},helper:{version:'1.10.0',build:'203'},compatibility:'compatible',helperFreshness:'outdated'}));
  await page.locator('.sim-helper-notice').waitFor({state:'visible'});assert.match(await page.locator('.sim-helper-notice').textContent(),/203/);
  assert.equal(await page.locator('.sim-connect').isEnabled(),true);
  await page.locator('.sim-helper-details summary').click();assert.match(await page.locator('.sim-helper-details').textContent(),/не перезапускает helper/);
  await page.evaluate(()=>window.mimicSimulatorFixture.delivery({compatibility:'incompatible',helperFreshness:'outdated'}));assert.equal(await page.locator('.sim-connect').isDisabled(),true);
  if(artifacts)await tile.screenshot({path:`${artifacts}/helper-${width}-${theme}.png`});
  await page.evaluate(()=>window.mimicSimulatorFixture.delivery({compatibility:'compatible',helperFreshness:'current'}));
  await tile.locator('.sim-choice').filter({hasText:'Second Device'}).click();await tile.locator('.simulator-image').waitFor({state:'visible'});
  assert.match(await tile.locator('.sim-switch').getAttribute('data-mimic-tooltip'),/Second Device/);
  assert.deepEqual(errors,[]);await page.close();
 }
 const page=await browser.newPage({viewport:{width:720,height:1000}});
 await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1&data=empty&simUnauthorized=1`);
 const tile=page.locator('[data-block="simulators"]');await tile.locator('.sim-compact-choose').waitFor();await tile.locator('.sim-compact-choose').click();
 await page.waitForFunction(()=>document.querySelector('.simulator-v2')?.dataset.connectionPhase==='workspaceSelection');
 assert.match(await tile.locator('.sim-compact-status').textContent(),/workspace/);await tile.locator('.sim-compact-cancel').click();
 await page.waitForFunction(()=>document.querySelector('.simulator-v2')?.dataset.connectionPhase==='needsWorkspace');
 await tile.locator('.sim-compact-choose').click();await page.evaluate(()=>window.mimicSimulatorFixture.chooseWorkspace());
 await page.waitForFunction(()=>document.querySelector('.simulator-v2')?.dataset.connectionPhase==='ready');
 assert.equal(await page.locator('.simulator-v2').getAttribute('data-connected'),'false');
 await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1&data=empty&simUnauthorized=1`);
 await tile.locator('.block-title').click();await page.waitForFunction(()=>document.querySelector('.simulator-v2')?.dataset.connectionPhase==='workspaceSelection');
 assert.equal(await page.evaluate(()=>window.mimicSimulatorFixture.calls().includes('simulator_ui_attach')),false);
 await page.evaluate(()=>window.mimicSimulatorFixture.chooseWorkspace());await tile.locator('.simulator-image').waitFor({state:'visible'});
 await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1&data=empty&simDevices=two&simSavedDevice=1&simInputUnavailable=1`);
 await tile.locator('.block-title').press('Enter');await tile.locator('.simulator-image').waitFor({state:'visible'});
 assert.match(await tile.locator('.sim-switch').getAttribute('data-mimic-tooltip'),/Second Device/);
 await page.waitForFunction(()=>document.querySelector('.simulator-v2')?.dataset.inputSource==='apple');
 await tile.locator('.sim-surface').click();
 await page.waitForFunction(()=>window.mimicSimulatorFixture.actions().some(a=>a.action.type==='tap'));
 await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1&data=empty&simRestoreRun=1`);
 await tile.locator('.simulator-image').waitFor({state:'visible'});
 await page.waitForFunction(()=>{const {top,bottom}=document.querySelector('.sim-viewport').getBoundingClientRect();return top>=-1&&bottom<=innerHeight+1;});
 assert.match(await tile.locator('.sim-switch').getAttribute('data-mimic-tooltip'),/iPhone Fixture/);
 const build=page.locator('[data-block="builds"]');
 await build.getByRole('button',{name:'Сборка и запуск',exact:true}).click();
 await page.waitForFunction(()=>window.mimicBuildFixture.calls().some(call=>call.operation==='run'));
 const runCalls=await page.evaluate(()=>window.mimicBuildFixture.calls().filter(call=>call.operation==='run'));
 assert.equal(runCalls.length,1);
 assert.equal(runCalls[0].parameters.destinationID,'AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA');
 for(const model of [17,18]){
  await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1&data=empty&simModel=iphone${model}pro`);
  await tile.locator('.block-title').click();
  const screen=tile.locator('.sim-surface'),frame=tile.locator('.sim-phone-frame');
  for(const landscape of [false,true]){
   if(landscape)await tile.getByRole('button',{name:'Поворот',exact:true}).click();
   await page.waitForFunction(landscape=>{
    const view=document.querySelector('.simulator-v2'),photo=view.querySelector('.simulator-image');
    return view.dataset.hidReady==='true'&&!photo.hidden&&photo.naturalWidth>0&&(photo.naturalWidth>photo.naturalHeight)===landscape;
   },landscape);
   assert.equal(await tile.locator('.sim-device').getAttribute('data-model-frame'),`iphone-${model}-pro`);
   assert.equal(await frame.isVisible(),true);
   assert.equal(await frame.evaluate(node=>getComputedStyle(node).rotate),landscape?'-90deg':'0deg');
   await screen.scrollIntoViewIfNeeded();
   const box=await screen.boundingBox(),outer=await frame.boundingBox();
   assert(outer.x<box.x&&outer.y<box.y&&outer.x+outer.width>box.x+box.width&&outer.y+outer.height>box.y+box.height);
   assert(Math.abs((outer.x+outer.width/2)-(box.x+box.width/2))<1);
   assert(Math.abs((outer.y+outer.height/2)-(box.y+box.height/2))<1);
   if(artifacts)await tile.locator('.sim-viewport').screenshot({path:`${artifacts}/iphone-${model}-pro-${landscape?'landscape':'portrait'}.png`});
   const size=landscape?[874,402]:[402,874];
   for(const [axis,far] of [[0,false],[0,true],[1,false],[1,true]]){
    const point=[box.width/2,box.height/2];
    point[axis]=far?[box.width,box.height][axis]-2:2;
    const before=await page.evaluate(()=>window.mimicSimulatorFixture.inputEvents().length);
    await screen.click({position:{x:point[0],y:point[1]}});
    await page.waitForFunction(before=>window.mimicSimulatorFixture.inputEvents().slice(before).some(event=>event.phase==='up'),before);
    const down=await page.evaluate(before=>window.mimicSimulatorFixture.inputEvents()[before],before);
    const expected=point.map((coordinate,index)=>coordinate/[box.width,box.height][index]*size[index]);
    assert.equal(down.phase,'down');
    assert(Math.abs(down.x-expected[0])<4&&Math.abs(down.y-expected[1])<4,`Edge touch ${model}/${landscape}/${axis}/${far}: ${down.x},${down.y}`);
    await page.waitForFunction(()=>document.querySelector('.simulator-v2').dataset.hidActive==='false');
   }
   const before=await page.evaluate(()=>window.mimicSimulatorFixture.inputEvents().length);
   await page.mouse.click((outer.x+box.x)/2,box.y+box.height/2);
   assert.equal(await page.evaluate(()=>window.mimicSimulatorFixture.inputEvents().length),before,'The frame itself cannot send a touch');
   await tile.locator('.sim-menu>summary').press('Enter');
   const toggle=tile.locator('.sim-frame-toggle');
   const radius=await screen.evaluate(node=>getComputedStyle(node).borderTopLeftRadius);
   await toggle.click();
   assert.equal(await toggle.getAttribute('aria-pressed'),'false');
   assert.equal(await frame.isVisible(),false);
   assert.equal(await tile.locator('.sim-device').evaluate(node=>getComputedStyle(node).borderTopWidth),'0px');
   assert(parseFloat(await screen.evaluate(node=>getComputedStyle(node).borderTopLeftRadius))>=parseFloat(radius));
   await toggle.click();
   assert.equal(await toggle.getAttribute('aria-pressed'),'true');
   assert.equal(await frame.isVisible(),true);
   await tile.locator('.sim-menu>summary').press('Enter');
  }
  assert.equal(await page.evaluate(()=>window.mimicSimulatorFixture.calls().filter(op=>op==='simulator_ui_attach').length),1,'Changing the frame preserves the viewer');
 }
 await page.close();
 console.log('PASS: simulator connection, viewer retention, and iPhone Pro frames, orientation, toggle and edge input');
 }
}finally{await browser.close();await new Promise(resolve=>server.close(resolve));}

// The fixture replaces only the host boundary. The panel and both real transports decode its responses.
async function buildHostHTML(packaged){
 const source=new URL('./panel.ts',import.meta.url).pathname;
 const sdk=`
  export class App {
   async connect(){}
   getHostContext(){return {};}
   getHostCapabilities(){return {};}
   async updateModelContext(){}
   async callServerTool({name,arguments:args}){return window.simHostCall(name,args);}
  }
  export class OpenAIExtensions {}
  export function applyDocumentTheme(){}
  export function applyHostStyleVariables(){}
 `;
 const bundle=await build({entryPoints:[source],bundle:true,write:false,format:'iife',plugins:[{name:'simulator-fixture-host',setup(api){
  api.onResolve({filter:/^(@modelcontextprotocol\/ext-apps|@openai\/mcp-extensions\/app)$/},()=>({path:'host',namespace:'fixture'}));
  api.onLoad({filter:/.*/,namespace:'fixture'},()=>({contents:sdk,loader:'js'}));
  api.onLoad({filter:/\/panel\.ts$/},async({path})=>({contents:await readFile(path,'utf8')+
   '\nObject.assign(window,{simHostData:{state:fixtureState,tool:fixtureTool,refresh}});',loader:'ts',resolveDir:new URL('.',import.meta.url).pathname}));
 }}]});
 return packaged.slice(0,packaged.lastIndexOf('<script>'))+'<script>'+bundle.outputFiles[0].text.replaceAll('</script','<\\/script')+'</script></body></html>';
}

async function verifyHostRecovery(){
 if(artifacts)await mkdir(artifacts,{recursive:true});
 const themes=[['light','tileGrid','light'],['dark','tileGrid','dark'],['win95','windows95','light'],['xp','windowsXP','light']];
 for(const host of ['codex','opencode'])for(const [theme,appearance,colorScheme] of themes){
  const page=await browser.newPage({viewport:{width:520,height:900},colorScheme,deviceScaleFactor:1,reducedMotion:'reduce'});
  page.setDefaultTimeout(6000);
  const errors=[];page.on('pageerror',error=>errors.push(error.message));
  try{
   await page.addInitScript(host=>{
    const calls=[];let initialized=false,failDiscovery=true,attempt=0;
    const call=async(name,args)=>{
     while(!window.simHostData)await new Promise(resolve=>setTimeout(resolve,5));
     const {state,tool}=window.simHostData;
     if(!initialized){
      initialized=true;state.tasks=[];state.builds=[];state.runs=[];
      state.layout={version:1,revision:1,rows:[{id:crypto.randomUUID(),slots:['simulators',null]}]};
     }
     calls.push({name,args});
     const operation=args?.operation;
     const privateKey=name.startsWith('simulator_ui_')?'mimic/simulator':name.startsWith('panel_')?'mimic/private':null;
     if(operation==='simulator_ui_devices'&&failDiscovery){
      failDiscovery=false;
      return{content:[],isError:true,_meta:{[privateKey]:{code:'unavailable'}}};
     }
     let value;
     if(name==='panel_poll_state')value={changed:true,revision:String(calls.length),state};
     else if(name==='get_state'||name==='open_panel')value=state;
     else if(operation==='simulator_ui_attach'&&++attempt===1)value={activity:{id:'failed-attach'}};
     else if(name==='get_simulator_activity'&&args.activityID==='failed-attach'){
      value={activity:{id:'failed-attach',status:window.failSimAttachment?'failed':'running',connectionStep:'authorize',errorCode:'requiresNativeAccess'},state:state.simulator};
     }else value=await tool(name,args);
     return privateKey?{content:[],_meta:{[privateKey]:structuredClone(value)}}:{content:[],structuredContent:structuredClone(value)};
    };
    window.simHostCalls=calls;window.simHostCall=call;
    if(host==='opencode')window.mimicOpenCode={call,sendMessage:async()=>'sent',openLink:async()=>{},onVisibility(callback){queueMicrotask(()=>callback(true));}};
   },host);
   await page.goto(`http://127.0.0.1:${server.address().port}/?appearance=${appearance}`);
   const card=page.locator('[data-block=simulators]'),status=card.locator('.sim-compact-status'),connect=card.locator('.retro-sim-watch');
   const operations=()=>page.evaluate(()=>window.simHostCalls.map(call=>call.args?.operation).filter(Boolean));
   await status.filter({hasText:'Не удалось загрузить устройства'}).waitFor();
   assert.equal((await operations()).filter(op=>op==='simulator_ui_devices').length,1);
   await connect.focus();await connect.press('Enter');
   await status.filter({hasText:'Готов к подключению'}).waitFor();
   await connect.focus();await connect.press('Enter');
   await status.filter({hasText:'Запрашиваем доступ Apple'}).waitFor();
   await page.evaluate(()=>{window.failSimAttachment=true;});
   await status.filter({hasText:'Не удалось подключиться'}).waitFor();
   await page.waitForFunction(()=>document.activeElement?.classList.contains('retro-sim-watch'));
   assert.equal(await card.locator('.retro-sim-stop').isVisible(),false);
   assert.equal((await operations()).filter(op=>op==='simulator_ui_detach').length,1);
   const bounds=await card.evaluate(node=>{
    const status=node.querySelector('.sim-compact-status').getBoundingClientRect();
    const button=node.querySelector('.retro-sim-watch').getBoundingClientRect();
    const card=node.getBoundingClientRect();
    return{height:card.height,gap:button.top-status.bottom,bottom:card.bottom-button.bottom,overflow:node.scrollWidth>node.clientWidth+1};
   });
   assert.equal(bounds.height,160);assert(bounds.gap>=4&&bounds.bottom>=4&&!bounds.overflow,JSON.stringify(bounds));
   if(artifacts)await card.screenshot({path:`${artifacts}/${host}-${theme}-mini-error.png`});
   await connect.press('Enter');await card.locator('.simulator-image').waitFor({state:'visible'});
   assert.equal(await card.evaluate(node=>node.classList.contains('expanded')),false);
   assert.equal((await operations()).filter(op=>op==='simulator_ui_attach').length,2);
   await card.locator('.retro-sim-stop').click();
   await card.locator('.simulator-image').waitFor({state:'hidden'});
   await page.evaluate(async()=>{
    window.simHostData.state.layout={version:1,revision:2,rows:[{id:crypto.randomUUID(),slots:['simulators']}]};
    window.simHostData.state.delivery={compatibility:'incompatible',helperFreshness:'outdated'};
    await window.simHostData.refresh();
   });
   await status.filter({hasText:'Плагин несовместим'}).waitFor();
   assert.equal(await connect.isVisible(),false);
   await card.locator('.sim-compact-helper summary').press('Enter');
   assert.match(await card.locator('.sim-compact-helper p').textContent(),host==='opencode'?/OpenCode/:/Codex/);
   if(artifacts)await card.screenshot({path:`${artifacts}/${host}-${theme}-full-helper.png`});
   assert.deepEqual(errors,[]);
   console.log(`PASS: ${host}/${theme} at 100% — discovery, pending Apple access, attach failure, retry, direct screen, helper recovery`);
  }finally{await page.close();}
 }
}
