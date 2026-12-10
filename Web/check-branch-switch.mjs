// Created by Василий Маслов on 07.10.2026.
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {readFile} from 'node:fs/promises';
import {createRequire} from 'node:module';
import {build} from 'esbuild';
const require=createRequire(import.meta.url),{chromium}=require(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const sdk=`
export class App {
 constructor(){window.fixtureApp=this;window.fixtureMessages=[];window.fixtureCalls=[];window.fixtureLinks=[];window.fixtureState={codexAppearance:{version:1,revision:0,selection:new URLSearchParams(location.search).get('appearance')??'tileGrid'},branchRebase:false,checkoutLocked:false,context:{checkoutId:'/fixture/project',branch:'feature/vmaslov/testflight-26.10.1-navigation-v2-profile-restoration',sha:'original',xcode:'/Applications/Xcode.app/Contents/Developer',appleTarget:null,profileID:null,profileRevision:null},actions:[],tasks:[],runs:[],builds:[],queue:[],layout:{version:1,revision:0,rows:[]},workspace:{drafts:{}},jenkinsConfigured:false};}
 async connect(){}
 getHostContext(){return {};}
 getHostCapabilities(){return {};}
 async callServerTool({name,arguments:args}){
  window.fixtureCalls.push({name,args});
  if(name==='get_state'||name==='open_panel')return {content:[],structuredContent:window.fixtureState};
  let result={};
  if(name==='panel_poll_state')result={changed:true,revision:'fixture',state:window.fixtureState};
  if(name==='panel_branch_preferences')window.fixtureState.branchRebase=args.enabled;
  if(name==='panel_branches'){
   if(args.origin){
    if(window.fixtureHoldOrigin)await new Promise(resolve=>{window.fixtureReleaseOrigin=resolve;});
    if(window.fixtureOriginError)return {isError:true,content:[],_meta:{'mimic/private':{message:'origin unavailable',code:'unavailable'}}};
    const branchChoices=(window.fixtureOriginBranches??[]).map(name=>({id:'origin:'+name,name,isRemote:true}));
    result={branches:branchChoices.map(branch=>branch.id),branchChoices};
    return {content:[],_meta:{'mimic/private':result}};
   }
   if(window.fixtureBranchError)return {isError:true,content:[],_meta:{'mimic/private':{message:'Не удалось прочитать ветки проекта.',code:'unavailable'}}};
   result={branches:window.fixtureBranches??['develop','feature/target']};
  }
  if(name==='panel_switch_branch'){window.fixtureState.checkoutLocked=false;window.fixtureState.branchSwitch={id:args.requestID,checkout:'/fixture/project',sourceBranch:window.fixtureState.context.branch,targetBranch:args.branch,phase:'rebaseConflict',holdsCheckout:false,delivery:'pending'};result=window.fixtureState.branchSwitch;}
  if(name==='panel_branch_delivery')result=null;
  if(name==='panel_open_branch_conflict'){window.fixtureState.checkoutLocked=true;Object.assign(window.fixtureState.branchSwitch,{phase:'awaitingAgent',holdsCheckout:true,delivery:'manual'});}
  if(name==='panel_release_branch'){await new Promise(resolve=>setTimeout(resolve,80));window.fixtureState.branchSwitch.worktreeRelease.released=true;window.fixtureState.branchSwitch.phase='succeeded';window.fixtureState.branchSwitch.holdsCheckout=false;window.fixtureState.branchSwitch.completedAt=Date.now();window.fixtureState.checkoutLocked=false;}
  if(name==='panel_cancel_branch_switch'){window.fixtureState.checkoutLocked=false;window.fixtureState.branchSwitch={...window.fixtureState.branchSwitch,phase:'cancelled',holdsCheckout:false};}
  return {content:[],_meta:{'mimic/private':result}};
 }
 async updateModelContext(){}
 async openLink(link){window.fixtureLinks.push(link);}
}
export function applyDocumentTheme(){}
export function applyHostStyleVariables(){}
export class OpenAIExtensions {
 message={send:async message=>{window.fixtureMessages.push(message);if(window.fixtureSendFailure)throw new Error('unknown delivery');return {};}};
 modelContext={update:async()=>{}};
}`;
const compiled=await build({entryPoints:[new URL('./panel.ts',import.meta.url).pathname],bundle:true,write:false,format:'iife',plugins:[{name:'fixture-host',setup(api){api.onResolve({filter:/^(@modelcontextprotocol\/ext-apps|@openai\/mcp-extensions\/app)$/},()=>({path:'host',namespace:'fixture'}));api.onLoad({filter:/.*/,namespace:'fixture'},()=>({contents:sdk,loader:'js'}));}}]});
const packaged=await readFile(new URL('../Sources/MimicMCP/Resources/panel.html',import.meta.url),'utf8');
const css=packaged.slice(packaged.indexOf('<style>')+7,packaged.indexOf('</style>'));
const html='<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>'+css+'</style><main id="app"></main><script>'+compiled.outputFiles[0].text.replaceAll('</script','<\\/script')+'</script>';
const server=createServer((_,res)=>{res.setHeader('Content-Type','text/html');res.end(html);});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
let browser;
try{
 browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});
 if(process.argv.includes('--picker-only'))await checkPicker(browser,`http://127.0.0.1:${server.address().port}`);
 else{
 const page=await browser.newPage(),errors=[];page.on('pageerror',error=>{errors.push(error.message);console.error('Fixture page:',error.message);});
 await page.goto(`http://127.0.0.1:${server.address().port}`);
 await page.locator('.chrome-branch').click();
 const refresh=async()=>{await page.locator('.chrome-more').click();await page.getByRole('button',{name:'Обновить',exact:true}).click();};
 const checkbox=page.getByRole('checkbox',{name:'Rebase на develop'});await checkbox.waitFor();
 assert.equal(await checkbox.isChecked(),false);assert.deepEqual(await page.evaluate(()=>window.fixtureMessages),[]);
 await checkbox.check();await page.waitForFunction(()=>window.fixtureState.branchRebase===true);
 assert.equal((await page.evaluate(()=>window.fixtureCalls.find(call=>call.name==='panel_branch_preferences'))).args.context.sha,'original');
 for(const width of [320,360,520]){
  await page.setViewportSize({width,height:700});
  const bounds=await checkbox.boundingBox(),settings=await page.locator('.chrome-more').boundingBox();
  assert(bounds.x>=0&&bounds.x+bounds.width<=width);assert(settings.x>=0&&settings.x+settings.width<=width);
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
  await page.screenshot({path:'/private/tmp/mimic-branch-'+width+'.png'});
 }
 await page.locator('.chrome-branch-option[data-branch="feature/target"]').click();
 await page.locator('[data-action=branch-switch]').click();
 await page.getByRole('region',{name:'Выбор ветки'}).waitFor({state:'hidden'});
 const resolve=page.getByRole('button',{name:'Разрешить в Codex'});
 await resolve.waitFor();
 assert(await page.locator('.chrome-branch').isEnabled());
 await refresh();
 assert.deepEqual(await page.evaluate(()=>window.fixtureMessages),[]);
 await resolve.click();await page.waitForFunction(()=>window.fixtureState.branchSwitch.delivery==='manual');
 assert.equal(await page.evaluate(()=>window.fixtureCalls.filter(call=>call.name==='panel_open_branch_conflict').length),1);
 assert.deepEqual(await page.evaluate(()=>window.fixtureMessages),[]);
 await page.emulateMedia({colorScheme:'dark'});await page.screenshot({path:'/private/tmp/mimic-branch-dark.png'});
 await page.evaluate(()=>{window.fixtureState.branchSwitch={...window.fixtureState.branchSwitch,phase:'succeeded',holdsCheckout:false,sourceBranch:'develop',stashName:'Mimic switch fixture develop → target',stashSHA:'backup',completedAt:Date.now()};});
 await refresh();
 await page.locator('.branch-progress').waitFor({state:'visible'});
 assert.equal(await page.locator('.branch-backup').textContent(),'Stash изменений из develop');
 await page.waitForTimeout(3000);
 await refresh();
 await page.locator('.branch-progress').waitFor({state:'hidden',timeout:3000});
 await refresh();
 assert.equal(await page.locator('.branch-progress').isVisible(),false);
 await page.evaluate(()=>{window.fixtureState.branchSwitch.phase='needsReview';});
 await refresh();
 await page.waitForTimeout(5100);
 assert.equal(await page.locator('.branch-progress').isVisible(),true);
 await page.evaluate(()=>{window.fixtureState.branchSwitch={...window.fixtureState.branchSwitch,phase:'failed',holdsCheckout:false,stashName:'planned-only',stashSHA:null,error:'В Git не указаны имя и рабочая почта.'};});
 await refresh();
 assert.equal(await page.locator('.branch-backup').isVisible(),false,'A planned stash is not a saved backup');
 assert((await page.locator('.branch-progress').innerText()).includes('В Git не указаны имя и рабочая почта.'));
 await page.evaluate(()=>{Object.assign(window.fixtureState.branchSwitch,{phase:'cancelled',error:null,rebaseBackupRef:'refs/mimic/rebase-recovery/fixture'});});
 await refresh();
 assert.equal(await page.locator('.branch-backup').textContent(),'Результат rebase сохранён');
 assert.equal(await page.locator('.branch-backup').getAttribute('data-mimic-tooltip'),'refs/mimic/rebase-recovery/fixture');
 // Release is a human app action; polling and Escape never acknowledge external activity.
 await page.evaluate(()=>{window.fixtureState.checkoutLocked=false;window.fixtureState.branchSwitch={id:crypto.randomUUID(),checkout:'/fixture/project',sourceBranch:'source',targetBranch:'feature/vmaslov/IOS-21329-webview-loader',phase:'awaitingWorktreeRelease',holdsCheckout:false,delivery:'pending',worktreeRelease:{token:crypto.randomUUID(),path:'/Users/fixture/Documents/Разработка мобильных приложений/ivi-ios-IOS-21329-webview-loader',commonDirectory:'/fixture/.git',branch:'feature/vmaslov/IOS-21329-webview-loader',head:'pinned',blockers:[]}};});
 await refresh();
 const releaseButton=page.locator('.branch-worktree-release').getByRole('button',{name:'Освободить и переключиться',exact:true});
 await releaseButton.click();
 const dialog=page.getByRole('dialog',{name:'Освободить и переключиться'});
 const releaseConfirm=dialog.getByRole('button',{name:'Освободить и переключиться',exact:true});
 assert.equal(await releaseConfirm.isEnabled(),false);
 await page.keyboard.press('Escape');await dialog.waitFor({state:'hidden'});
 assert.equal(await releaseButton.evaluate(el=>el===document.activeElement),true);
 assert.equal(await page.evaluate(()=>window.fixtureCalls.filter(c=>c.name==='panel_release_branch').length),0);
 await releaseButton.click();
 for(const width of [320,360,520]){
  await page.setViewportSize({width,height:800});
  assert(await dialog.evaluate(el=>el.scrollWidth<=el.clientWidth+1),'Release confirmation must wrap long identifiers');
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth+1));
  await releaseConfirm.scrollIntoViewIfNeeded();
 }
 await dialog.getByRole('checkbox',{name:'Работа в этой папке остановлена'}).check();
 await releaseConfirm.dblclick();
 await page.waitForFunction(()=>window.fixtureState.branchSwitch.worktreeRelease.released===true);
 assert.equal(await page.evaluate(()=>window.fixtureCalls.filter(c=>c.name==='panel_release_branch').length),1);
 const releaseCall=await page.evaluate(()=>window.fixtureCalls.find(c=>c.name==='panel_release_branch'));
 assert.equal(releaseCall.args.confirmed,true);assert.equal('path' in releaseCall.args,false);
 await refresh();
 assert((await page.locator('.branch-worktree-release').innerText()).includes('Ветка освобождена'));
 assert.equal(await page.getByRole('button',{name:'Открыть чат для архивирования'}).count(),0);
 await page.evaluate(()=>{window.fixtureState.branchSwitch.worktreeRelease.archiveThreadID='related-chat';});
 await refresh();
 await page.getByRole('button',{name:'Открыть чат для архивирования'}).click();
 assert.equal(await page.evaluate(()=>window.fixtureMessages.length),0,'Archive navigation must not send a message');
 assert.equal(await page.evaluate(()=>window.fixtureLinks.length),1);
 assert.deepEqual(errors,[]);
 console.log('PASS: saved checkbox, exact checkout/request ID, long branch at 320/360/520, immediate close, manual conflict handoff, and worktree release.');
 }
}finally{await browser?.close();server.close();}

/** Exercise the same picker and production theme CSS through both host transports at 100%. */
async function checkPicker(browser,url){
 const themes=[['light','tileGrid','light'],['dark','tileGrid','dark'],['win95','windows95','light'],['xp','windowsXP','light']];
 for(const host of ['codex','opencode']){
  for(const [name,appearance,colorScheme] of themes){
   const page=await browser.newPage({viewport:{width:360,height:400},colorScheme,deviceScaleFactor:1,reducedMotion:'reduce'});
   const errors=[];page.on('pageerror',error=>errors.push(error.message));page.setDefaultTimeout(5000);
   try{
    await page.addInitScript(host=>{
     window.fixtureBranches=['feature/vmaslov/testflight-26.10.1-navigation-v2-profile-restoration','develop',
      ...Array.from({length:9},(_,i)=>'feature/checkout/payment-summary-'+i),'refs/remotes/origin/feature/cached'];
     window.fixtureOriginBranches=['develop','feature/target'];
     window.fixtureHoldOrigin=true;
     if(host==='opencode')window.mimicOpenCode={
      call:(name,args)=>window.fixtureApp.callServerTool({name,arguments:args}),
      sendMessage:async(text,newChat)=>{window.fixtureMessages.push({text,newChat});return 'sent';},
      openLink:async()=>{},onVisibility:callback=>{window.fixtureVisibility=callback;}
     };
    },host);
    await page.goto(url+'?appearance='+appearance);
    await page.waitForFunction(expected=>document.documentElement.dataset.appearance===expected,appearance);
    const trigger=page.locator('.chrome-branch'),picker=page.getByRole('region',{name:'Выбор ветки'});
    const viewport=picker.locator('.chrome-branch-viewport'),search=picker.getByRole('searchbox');
    const close=picker.getByRole('button',{name:'Закрыть',exact:true});
    const checkbox=picker.getByRole('checkbox',{name:'Rebase на develop'});
    await trigger.click();
    await picker.getByText('Загружаем список веток с origin…').waitFor();
    assert.equal(await picker.getByRole('option').count(),11);
    const rebaseAction=picker.locator('[data-action=branch-switch]');
    assert(await rebaseAction.isDisabled());
    await rebaseAction.evaluate(button=>button.click());
    assert.equal(await page.evaluate(()=>window.fixtureCalls.filter(call=>call.name==='panel_switch_branch').length),0);
    const local=picker.getByRole('option',{name:'develop local',exact:true});
    await local.focus();await page.keyboard.press('Enter');
    assert.equal(await picker.locator('[data-action=branch-switch]').isEnabled(),true);
    await page.waitForFunction(()=>typeof window.fixtureReleaseOrigin==='function');
    await page.evaluate(()=>{window.fixtureHoldOrigin=false;window.fixtureReleaseOrigin();});
    await picker.getByRole('option',{name:'feature/target origin',exact:true}).waitFor();
    assert.equal(await picker.getByRole('option').count(),12);
    assert.equal(await local.evaluate(el=>el===document.activeElement&&el.getAttribute('aria-selected')==='true'),true);
    const rowSelector='.chrome-branch-option[data-branch="feature/checkout/payment-summary-0"]';
    const otherRow=picker.locator(rowSelector);
    const background=()=>otherRow.evaluate(node=>{
     const style=getComputedStyle(node);
     return [style.backgroundColor,style.backgroundImage,style.borderColor,style.boxShadow];
    });
    const idle=await background();
    // Freeze the pointer pseudo-state so the short-lived tooltip cannot change what the snapshot samples.
    const devtools=await page.context().newCDPSession(page);
    await devtools.send('DOM.enable');
    await devtools.send('CSS.enable');
    const {root}=await devtools.send('DOM.getDocument');
    const {nodeId}=await devtools.send('DOM.querySelector',{nodeId:root.nodeId,selector:rowSelector});
    assert(nodeId);
    await devtools.send('CSS.forcePseudoState',{nodeId,forcedPseudoClasses:['hover']});
    await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
    assert.notDeepEqual(await background(),idle);
    await devtools.send('CSS.forcePseudoState',{nodeId,forcedPseudoClasses:[]});
    await otherRow.click();
    assert.equal(await otherRow.getAttribute('aria-selected'),'true');
    assert.equal(await page.evaluate(()=>window.fixtureCalls.filter(call=>call.name==='panel_switch_branch').length),0);
    await search.focus();
    assert.equal(await page.locator('.chrome-rebase-button').isVisible(),false);
    assert.equal(await search.evaluate(el=>el===document.activeElement),true);
    assert.match(await picker.locator('.chrome-current-branch').innerText(),/^Текущая: feature\/vmaslov/);
    for(const width of [360,320]){
     await page.setViewportSize({width,height:400});
     await viewport.evaluate(el=>el.scrollTop=0);
     const bounds=await picker.boundingBox(),header=await close.boundingBox();
     assert(bounds.x>=0&&bounds.x+bounds.width<=width+1&&bounds.y+bounds.height<=400);
     assert(await viewport.evaluate(el=>el.scrollHeight>el.clientHeight&&el.scrollWidth<=el.clientWidth));
     assert(await picker.evaluate(el=>Array.from(el.querySelectorAll('*')).filter(node=>
      ['auto','scroll'].includes(getComputedStyle(node).overflowY)&&node.scrollHeight>node.clientHeight+1).length===1));
     const rail=picker.locator('.retro-scrollbar');
     if(appearance!=='tileGrid'){
      const thumb=await rail.locator('.retro-scroll-thumb').boundingBox(),track=await rail.locator('.retro-scroll-track').boundingBox();
      const fraction=await viewport.evaluate(el=>el.clientHeight/el.scrollHeight);
      assert(Math.abs(thumb.height-Math.min(track.height,Math.max(17,track.height*fraction)))<=1);
      await page.mouse.move(thumb.x+thumb.width/2,thumb.y+thumb.height/2);
      await page.mouse.down();await page.mouse.move(thumb.x+thumb.width/2,track.y+track.height,{steps:8});await page.mouse.up();
      assert(await viewport.evaluate(el=>el.scrollTop>0));
     }else assert.equal(await rail.isVisible(),false);
     await checkbox.scrollIntoViewIfNeeded();
     assert.deepEqual(await close.boundingBox(),header);
     if(process.env.MIMIC_W2_RENDER_DIR&&width===360){
      await viewport.evaluate(el=>el.scrollTop=0);
      await page.screenshot({path:process.env.MIMIC_W2_RENDER_DIR+'/'+host+'-'+name+'.png'});
     }
    }
    await checkbox.check();await page.waitForFunction(()=>window.fixtureState.branchRebase);
    await search.fill('нет-такой-ветки');await picker.getByText('Ветки не найдены. Измените запрос.').waitFor();
    await page.keyboard.press('Escape');await picker.waitFor({state:'hidden'});
    assert.equal(await trigger.evaluate(el=>el===document.activeElement),true);
    await page.evaluate(()=>window.fixtureOriginError=true);
    await trigger.click();await picker.getByText('Не удалось получить список веток с origin.').waitFor();
    await search.fill('');
    await picker.getByRole('option',{name:'feature/cached origin',exact:true}).waitFor();
    assert.equal(await local.isEnabled(),true);
    await page.evaluate(()=>window.fixtureOriginError=false);
    await picker.getByRole('button',{name:'Повторить',exact:true}).click();
    await picker.getByRole('option',{name:'feature/target origin',exact:true}).waitFor();
    assert.equal(await picker.getByRole('option',{name:'feature/cached origin',exact:true}).count(),0);
    await page.keyboard.press('Escape');await picker.waitFor({state:'hidden'});
    await page.evaluate(()=>window.fixtureBranchError=true);
    await trigger.click();await picker.getByText('Не удалось прочитать ветки проекта.').waitFor();
    await page.evaluate(()=>window.fixtureBranchError=false);
    await picker.getByRole('button',{name:'Повторить',exact:true}).click();
    await search.fill('origin/feature/target');await picker.getByRole('option').last().waitFor();
    assert.equal(await picker.getByRole('option').count(),1);
    await search.press('ArrowDown');
    assert.equal(await picker.getByRole('option').evaluate(el=>el===document.activeElement),true);
    await page.keyboard.press('Enter');
    await picker.locator('[data-action=branch-switch]').click();
    await picker.waitFor({state:'hidden'});
    await page.getByText('Конфликт rebase. Исходная ветка сохранена.').waitFor();
    assert.equal(await trigger.isEnabled(),true);
    assert.deepEqual(await page.evaluate(()=>window.fixtureMessages),[]);
    await page.getByRole('button',{name:'Разрешить в Codex'}).click();
    await page.waitForFunction(()=>window.fixtureState.branchSwitch?.delivery==='manual');
    assert.deepEqual(await page.evaluate(()=>window.fixtureMessages),[]);
    await page.getByRole('button',{name:'Отменить переключение'}).click();
    await page.waitForFunction(()=>window.fixtureState.branchSwitch?.phase==='cancelled');
    await trigger.click();await picker.getByRole('option').last().waitFor();
    assert.equal(await search.inputValue(),'origin/feature/target');
    const calls=await page.evaluate(()=>window.fixtureCalls);
    assert.equal(calls.filter(({name})=>name==='panel_switch_branch').length,1);
    assert.equal(calls.find(({name})=>name==='panel_switch_branch').args.branch,'origin:feature/target');
    assert.equal(calls.filter(({name})=>name==='panel_cancel_branch_switch').length,1);
    assert.equal(calls.filter(({name})=>name==='panel_open_branch_conflict').length,1);
    assert.equal(calls.filter(({name})=>name==='panel_branch_delivery').length,0);
    assert.equal(calls.some(({name})=>name==='open_panel'),host==='opencode');
    await search.focus();
    const nextAppearance=appearance==='windowsXP'?'tileGrid':'windowsXP';
    await page.evaluate(next=>{
     window.fixtureState.codexAppearance={version:1,revision:1,selection:next};
     if(window.fixtureVisibility)window.fixtureVisibility(true);
     else window.fixtureApp.ontoolresult({structuredContent:window.fixtureState});
    },nextAppearance);
    await page.waitForFunction(expected=>document.documentElement.dataset.appearance===expected,nextAppearance);
    assert.equal(await search.inputValue(),'origin/feature/target');
    assert.equal(await search.evaluate(el=>el===document.activeElement),true);
    await close.click();await picker.waitFor({state:'hidden'});
    assert.equal(await trigger.evaluate(el=>el===document.activeElement),true);
    assert.deepEqual(errors,[]);
    console.log('PASS W2 '+host+' '+name+' 360×400 / 320×400 at 100% ready focus hover pressed disabled loading empty error');
   }finally{await page.close();}
  }
 }
}
