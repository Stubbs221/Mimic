//
//  check-bootstrap-history.mjs
//  Mimic
//
//  Created by Василий Маслов on 09.10.2026.
import assert from 'node:assert/strict';
import {readFile,mkdir} from 'node:fs/promises';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';
import {build} from 'esbuild';
const require=createRequire(import.meta.url);
const {chromium}=require(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const hostsOnly=process.argv.includes('--hosts-only');
const compactOnly=process.argv.includes('--compact-only');
const packaged=await readFile(new URL('../Sources/MimicMCP/Resources/panel.html',import.meta.url),'utf8');
const html=hostsOnly||compactOnly?await bootstrapHostHTML(packaged):packaged;
const server=createServer((_,response)=>{response.setHeader('Content-Type','text/html');response.end(html);});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});
const output=process.env.MIMIC_BOOTSTRAP_WEB_EVIDENCE??'/private/tmp/Mimic-bootstrap-v2-web-history';await mkdir(output,{recursive:true});
try{
 if(hostsOnly||compactOnly)await verifyHosts(`http://127.0.0.1:${server.address().port}`);
 else {
 const page=await browser.newPage({viewport:{width:440,height:1200}}),errors=[];
 page.on('pageerror',error=>errors.push(error.message));
 await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1`);
 await page.waitForFunction(()=>!!window.mimicBootstrapFixture);
 await page.evaluate(()=>window.mimicBootstrapFixture.empty());
 const older=await page.evaluate(()=>window.mimicBootstrapFixture.task('succeeded'));
 const active=await page.evaluate(()=>window.mimicBootstrapFixture.task('running','ios',false,'',true));
 await page.evaluate(id=>window.mimicBootstrapFixture.output(id,'| Dependency | Version |\r\n| A | 1.0 |\r\n'),active);
 await page.getByRole('button',{name:'История',exact:true}).click();
 const rows=page.locator('.bootstrap-history-row');
 assert.equal(await rows.count(),2);
 const oldRow=rows.filter({has:page.locator(`[aria-controls="bootstrap-history-${older}"]`)});
 await oldRow.locator('.item').click();
 assert.equal(await oldRow.locator('h2,.bootstrap-history-step:visible,progress:visible').count(),0,'old run never shows active progress or another header');
 assert.equal(await oldRow.locator('.status').count(),1);
 assert.equal(await oldRow.locator('.terminal-host').count(),1);
 assert.equal(await oldRow.locator('.terminal-host').evaluate(n=>n.getBoundingClientRect().height),240);
 const activeRow=rows.filter({has:page.locator(`[aria-controls="bootstrap-history-${active}"]`)});
 await activeRow.locator('.item').click();
 const card=page.locator('.panel-block[data-block=bootstrap]');
 const historyTerminal=activeRow.locator('.terminal-host'),cardTerminal=card.locator('.terminal-host');
 await page.waitForTimeout(1000);
 await historyTerminal.evaluate(n=>window.historyTerminalIdentity=n);
 await cardTerminal.evaluate(n=>window.cardTerminalIdentity=n);
 assert(await page.evaluate(()=>window.historyTerminalIdentity!==window.cardTerminalIdentity));
 assert((await historyTerminal.locator('.xterm-screen').innerText()).includes('| Dependency | Version |'));
 assert.equal(await activeRow.locator('progress:visible').count(),1);
 const input=historyTerminal.locator('.xterm-helper-textarea');await historyTerminal.click();await input.focus();
 assert.equal(await historyTerminal.getAttribute('data-selected'),'true');assert.equal(await cardTerminal.getAttribute('data-selected'),'false');
 await page.waitForTimeout(5100);
 assert(await input.evaluate(n=>document.activeElement===n),'poll preserves history terminal focus');
 assert(await historyTerminal.evaluate(n=>n===window.historyTerminalIdentity));
 assert(await cardTerminal.evaluate(n=>n===window.cardTerminalIdentity),'history never replaces card screen');
 await page.evaluate(()=>window.mimicBootstrapFixture.task('failed','ios',true,'Очень длинная ошибка '.repeat(30),true));
 assert(await activeRow.getByRole('button',{name:'Разобрать ошибку',exact:true}).isVisible());
 assert.equal(await activeRow.locator('.bootstrap-history-diagnostic textarea').count(),0,'editor opens only by action');
 await activeRow.getByRole('button',{name:'Разобрать ошибку',exact:true}).click();
 const editor=activeRow.getByRole('textbox',{name:'Диагностика локальной задачи',exact:true});await editor.fill('History edit');await editor.focus();
 await page.waitForTimeout(1100);assert(await editor.evaluate(n=>document.activeElement===n));
 await activeRow.getByRole('button',{name:'Закрыть диагностику',exact:true}).click();
 for(const width of [320,360,440,560])for(const colorScheme of ['light','dark']){
  await page.setViewportSize({width,height:1300});await page.emulateMedia({colorScheme});
  await page.waitForTimeout(120);
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
  const bounds=await activeRow.boundingBox();for(const button of await activeRow.locator('button:visible').all()){
   const rect=await button.boundingBox();assert(rect.x>=bounds.x&&rect.x+rect.width<=bounds.x+bounds.width+1);
  }
  assert.equal(await activeRow.locator('h2').count(),0);assert.equal(await activeRow.locator('.status').count(),1);
  await activeRow.screenshot({path:`${output}/history-${width}-${colorScheme}-13.png`});
 }
 await activeRow.locator('.item').click();assert.equal(await activeRow.locator('.bootstrap-history-details:visible').count(),0);
 await activeRow.locator('.item').click();assert(await historyTerminal.evaluate(n=>n===window.historyTerminalIdentity),'collapse retains history screen');
 // Exercise the same disclosure with local tasks, native builds and remote CI runs.
 const history=page.locator('.history-card'),row=id=>history.locator('.history-row').filter({has:page.locator(`[aria-controls="${id}"]`)});
 const longBranch='feature/IOS-21469-navigation-subscription-profile-'.repeat(5);
 const taskRecords=await page.evaluate(longBranch=>{
  const context={...window.mimicToolsFixture.context(),branch:longBranch};
  const base={context,diagnosticAvailable:false,canCancel:false,createdAt:'2026-11-12T11:00:00Z',startedAt:'2026-11-12T11:00:00Z',finishedAt:'2026-11-12T11:01:52Z'};
  const cleanup={...base,id:'cleanup',title:'Очистка DerivedData',toolID:'derivedDataCleanup',status:'succeeded'};
  const live={...base,id:'live',title:'Проверка проекта',status:'running',progress:'Проверяем настройки',canCancel:true,startedAt:new Date(Date.now()-5000).toISOString(),finishedAt:null};
  const build={...base,id:'build',title:'build',actionKey:'operation.build',status:'failed',errorCode:'configuration',diagnosticAvailable:true,
   parameters:{operation:'build',backend:'cli',scheme:'Fixture',configuration:'Debug',destinationID:'Fixture destination',workspaceTab:''}};
  const run={id:'ci',branch:'feature/ci-fixture',plan:'SMOKE',status:'failed',createdAt:base.createdAt,error:'Fixture CI failure',jenkinsURL:'https://example.com/jenkins',gitlabURL:'https://example.com/gitlab',jobs:[{name:'UI Tests',status:'failed',url:'https://example.com/jobs',allowFailure:false}]};
  window.mimicChromeFixture.update({tasks:[cleanup,live],builds:[build],runs:[run]});
  window.mimicBootstrapFixture.output('live','Live task transcript\r\n');
  window.mimicBootstrapFixture.output('cleanup','Removed 26 cache entries\r\n');
  return {cleanup,live,build,run};
 },longBranch);
 const cleanup=row('history-task-cleanup'),live=row('history-task-live'),build=row('history-build-build'),ci=row('history-run-ci');
 assert.equal(await cleanup.locator('.item-duration').innerText(),'01:52');
 await cleanup.locator('.item').press('Enter');
 assert.equal(await cleanup.locator('.item').getAttribute('aria-expanded'),'true');
 assert.equal(await cleanup.locator('.status,.item-title').count(),2);
 assert.equal(await cleanup.locator('.history-details h2,.history-details .status').count(),0);
 await cleanup.getByRole('button',{name:'Терминал',exact:true}).click();
 await cleanup.locator('.xterm-screen').getByText('Removed 26 cache entries').waitFor();
 await cleanup.locator('.item').press('Space');
 assert.equal(await cleanup.locator('.history-details:visible').count(),0);
 await live.locator('.item').press('Enter');
 assert(await live.getByRole('button',{name:'Отменить задачу',exact:true}).isEnabled());
 await live.getByRole('button',{name:'Терминал',exact:true}).click();
 await live.locator('.xterm-screen').getByText('Live task transcript').waitFor();
 const liveTerminal=live.locator('.terminal-host');
 await liveTerminal.evaluate(node=>{window.liveHistoryTerminal=node;node.querySelector('textarea').focus();});
 await page.evaluate(({cleanup,live})=>window.mimicChromeFixture.update({tasks:[cleanup,{...live,progress:'Проверяем зависимости'}]}),taskRecords);
 assert(await liveTerminal.evaluate(node=>node===window.liveHistoryTerminal&&node.contains(document.activeElement)));
 const liveDuration=await live.locator('.item-duration').innerText();
 await page.waitForFunction(previous=>document.querySelector('[aria-controls="history-task-live"] .item-duration').textContent!==previous,liveDuration);
 await build.locator('.item').press('Enter');
 assert.equal(await live.locator('.history-details:visible').count(),0);
 assert.equal(await build.locator('.status').count(),1);
 assert(await build.getByRole('button',{name:'Разобрать ошибку',exact:true}).isEnabled());
 await build.locator('summary').click();
 assert.match(await build.locator('details').innerText(),/Fixture destination/);
 await ci.locator('.item').press('Enter');
 assert.equal(await ci.locator('.status').count(),1);
 assert(await ci.getByRole('link',{name:'Jenkins'}).isVisible());
 assert(await ci.getByText('Fixture CI failure').isVisible());
 assert(await ci.getByText(/UI Tests/).isVisible());
 // Direct navigation must be able to reveal a record beyond the list limit.
 await page.evaluate(({cleanup,live})=>{
  const newer=Array.from({length:101},(_,index)=>({...cleanup,id:'recent-'+index,createdAt:'2026-11-13T11:00:00Z'}));
  window.mimicChromeFixture.update({tasks:[cleanup,live,...newer]});
 },taskRecords);
 assert.equal(await live.count(),0);
 await page.getByRole('button',{name:/Проверка проекта · /}).click();
 assert.equal(await live.locator('.item').getAttribute('aria-expanded'),'true');
 assert(await live.locator('.item').evaluate(node=>node.getBoundingClientRect().top<innerHeight));
 await live.locator('.item').press('Space');
 assert(await live.locator('.item').evaluate(node=>document.activeElement===node));
 await page.evaluate(({cleanup,live})=>window.mimicChromeFixture.update({tasks:[cleanup,live]}),taskRecords);
 await cleanup.locator('.item').press('Enter');
 for(const [appearance,scheme]of [['tileGrid','light'],['tileGrid','dark'],['windows95','light'],['windowsXP','light']]){
  await page.evaluate(appearance=>window.mimicToolsFixture.appearance(appearance),appearance);
  await page.emulateMedia({colorScheme:scheme});
  await page.setViewportSize({width:320,height:900});
  assert(await cleanup.evaluate(node=>node.scrollWidth<=node.clientWidth+1),'history row fits '+appearance+' at 100%');
  await cleanup.screenshot({path:`${output}/cleanup-${appearance}-${scheme}-100.png`});
 }
 assert.deepEqual(errors,[]);
 console.log('PASS: Bootstrap, cleanup, live task, failed build and CI history; inline disclosure, one header/status, terminal identity and focus, older record navigation, four appearances at 100%');
 }
}finally{await browser.close();server.close();}

async function bootstrapHostHTML(packaged){
 const panelPath=new URL('./panel.ts',import.meta.url).pathname;
 const sdk=`
 export class App {
  async connect(){}
  getHostContext(){return {};}
  getHostCapabilities(){return {};}
  async updateModelContext(){}
  async callServerTool({name,arguments:args}){return window.bootstrapHostCall(name,args);}
 }
 export class OpenAIExtensions {}
 export function applyDocumentTheme(){}
 export function applyHostStyleVariables(){}
 `;
 const bundle=await build({entryPoints:[panelPath],bundle:true,write:false,format:'iife',plugins:[{name:'bootstrap-fixture-host',setup(api){
  api.onResolve({filter:/^(@modelcontextprotocol\/ext-apps|@openai\/mcp-extensions\/app)$/},()=>({path:'host',namespace:'fixture'}));
  api.onLoad({filter:/.*/,namespace:'fixture'},()=>({contents:sdk,loader:'js'}));
  api.onLoad({filter:/\/panel\.ts$/},async ({path})=>({
   contents:await readFile(path,'utf8')+'\nObject.assign(window,{bootstrapHostData:{state:fixtureState,tool:fixtureTool,output:fixtureTranscripts,get inputs(){return fixtureInputCount;}}});',
   loader:'ts',resolveDir:new URL('.',import.meta.url).pathname
  }));
 }}]});
 return packaged.slice(0,packaged.lastIndexOf('<script>'))+'<script>'+bundle.outputFiles[0].text.replaceAll('</script','<\\/script')+'</script></body></html>';
}

async function verifyHosts(url){
 const themes=[['light','tileGrid','light'],['dark','tileGrid','dark'],['win95','windows95','light'],['xp','windowsXP','light']];
 for(const host of ['codex','opencode'])for(const [name,appearance,colorScheme] of themes)
 for(const size of compactOnly?['Mini','Full']:[null]){
  const page=await browser.newPage({viewport:{width:size?560:440,height:760},colorScheme,deviceScaleFactor:1,reducedMotion:'reduce'});
  const errors=[];page.on('pageerror',error=>errors.push(error.message));page.setDefaultTimeout(6500);
  try{
   await page.addInitScript(({host,size})=>{
    let configured=false;
    const calls=[];
    const call=async(name,args)=>{
     while(!window.bootstrapHostData)await new Promise(resolve=>setTimeout(resolve,5));
     const data=window.bootstrapHostData,state=data.state;
     if(!configured){
      configured=true;
      const base={title:'Bootstrap iOS',createdAt:new Date().toISOString(),context:state.context,canCancel:false,diagnosticAvailable:false,
       bootstrap:{platform:'ios',fraction:.4,resolvedSteps:4,totalSteps:10,stages:['dependencies','uiTests','setup']}};
      window.bootstrapHostTasks=[{...base,id:'running',status:'running',canCancel:true,terminalAvailable:true,progress:'Запуск UI-тестов',needsInput:true,
       bootstrap:{...base.bootstrap,phase:'running',currentStage:'uiTests',completedStages:['dependencies']}},
      {...base,id:'failed',status:'failed',diagnosticAvailable:true,terminalAvailable:false,error:'Не удалось загрузить InfrastructureDependencyRegistryConfiguration из registry.example.invalid',
       bootstrap:{...base.bootstrap,phase:'failed',canRepeat:true}}];
      data.output.set('running','Fixture bootstrap\r\nContinue? [y/N]\r\n');data.output.set('failed','');
      state.tasks=[];
      if(size)state.layout={version:1,revision:1,rows:[{id:crypto.randomUUID(),slots:size==='Mini'?['bootstrap','cleanup']:['bootstrap']}]};
     }
     calls.push({name,args});let value;
     if(name==='panel_poll_state')value={changed:true,revision:String(calls.length),state};
     else if(name==='panel_repeat_bootstrap'){
      const source=state.tasks.find(task=>task.id===args.taskID);
      value={...source,id:args.requestID,status:'queued',error:null,canCancel:true,bootstrap:{...source.bootstrap,phase:'queued',canRepeat:false}};
      state.tasks.unshift(value);
     }else if(name==='get_state'||name==='open_panel')value=state;
     else value=await data.tool(name,args);
     return name.startsWith('panel_')?{content:[],_meta:{'mimic/private':structuredClone(value)}}:{content:[],structuredContent:structuredClone(value)};
    };
    window.bootstrapHostCalls=calls;window.bootstrapHostCall=call;
    if(host==='opencode')window.mimicOpenCode={call,sendMessage:async()=>'sent',openLink:async()=>{},onVisibility(callback){callback(true);}};
   },{host,size});
   await page.goto(`${url}/?appearance=${appearance}`);
   const card=page.locator('.panel-block[data-block=bootstrap]');
   if(size){
    const title=card.locator('.block-title'),launch=card.getByRole('button',{name:'iOS',exact:true});
    const collapsed=async()=>{
     assert.equal(await title.getAttribute('aria-expanded'),'false');
     assert.equal(Math.round((await card.boundingBox()).height),160);
    };
    await launch.waitFor();
    await collapsed();
    await launch.focus();
    assert(await launch.evaluate(el=>el===document.activeElement));
    await launch.press('Enter');
    await page.waitForFunction(()=>window.bootstrapHostCalls.some(call=>call.name==='run_local_action'));
    const request=await page.evaluate(()=>window.bootstrapHostCalls.filter(call=>call.name==='run_local_action'));
    assert.equal(request.length,1);
    assert.equal(request[0].args.parameters.platform,'ios');
    await page.evaluate(id=>{
     const data=window.bootstrapHostData,running=window.bootstrapHostTasks[0];
     data.state.tasks=[{...running,id,actionID:'prepare',terminalAvailable:false,needsInput:false}];
     document.dispatchEvent(new Event('visibilitychange'));
    },request[0].args.requestID);
    const track=card.locator('progress.bootstrap-progress:visible');
    await track.waitFor();
    assert.equal(await track.getAttribute('value'),'0.4');
    const stop=card.getByRole('button',{name:'Остановить',exact:true});
    await stop.press('Space');
    await page.waitForFunction(id=>window.bootstrapHostCalls.some(call=>call.name==='cancel_local_task'&&call.args.taskID===id),request[0].args.requestID);
    await stop.waitFor({state:'hidden'});
    await page.evaluate(()=>{
     window.bootstrapHostData.state.tasks=[{...window.bootstrapHostTasks[1],actionID:'prepare'}];
     document.dispatchEvent(new Event('visibilitychange'));
    });
    await card.locator('.bootstrap-state').getByText(/ошиб|сбой|не удалось/i).waitFor();
    await launch.waitFor();
    await collapsed();
    await page.setViewportSize({width:320,height:760});
    assert(await card.evaluate(node=>node.scrollWidth<=node.clientWidth+1));
    await collapsed();
    assert.deepEqual(errors,[]);
    console.log(`PASS Bootstrap ${host} ${name} ${size} at 100% direct launch, actual 4/10, keyboard cancellation, failed state`);
    continue;
   }
   await card.locator('.block-title').click();
   const example=card.locator('.bootstrap-placeholder:visible');
   await example.getByText('Пример вывода',{exact:false}).waitFor();
   assert.match(await example.locator('.bootstrap-placeholder-sample').innerText(),/\$ mimic bootstrap ios/);
   const notice=card.getByText('Запуск закроет Xcode',{exact:true});
   assert(await notice.isVisible());
   assert.equal(await notice.locator('..').getAttribute('data-mimic-tooltip'),null);
   assert.equal(await card.getByText('О подготовке проекта',{exact:true}).count(),0);
   await card.screenshot({path:`${output}/${host}-${name}-first-run.png`});
   await page.evaluate(()=>{
    window.bootstrapHostData.state.tasks=[window.bootstrapHostTasks[1]];
    document.dispatchEvent(new Event('visibilitychange'));
   });
   await example.getByText('Вывод этого запуска недоступен',{exact:true}).waitFor();
   assert(await example.getByText('Пример вывода',{exact:false}).isVisible());
   const technical=card.locator('.bootstrap-technical');
   await technical.getByText('Технические данные',{exact:true}).click();
   assert(await technical.evaluate(node=>node.open&&node.closest('.panel-block').classList.contains('expanded')));
   await technical.getByText('Технические данные',{exact:true}).click();
   await page.evaluate(()=>{
    window.bootstrapHostData.state.tasks=[...window.bootstrapHostTasks];
    document.dispatchEvent(new Event('visibilitychange'));
   });
   const cardTerminal=card.locator('.terminal-host');
   await cardTerminal.locator('.xterm-screen').getByText('Continue? [y/N]',{exact:false}).waitFor();
   assert.equal(await notice.isVisible(),false);
   assert.equal(await cardTerminal.evaluate(node=>getComputedStyle(node).paddingInlineStart),'16px');
   await card.screenshot({path:`${output}/${host}-${name}-extended.png`});
   await page.setViewportSize({width:320,height:760});
   await page.getByRole('button',{name:'История',exact:true}).click();
   const running=page.locator('.bootstrap-history-row').filter({has:page.locator('[aria-controls="bootstrap-history-running"]')});
   await running.locator('.item').press('Enter');
   const terminal=running.locator('.terminal-host');
   await terminal.locator('.xterm-screen').getByText('Continue? [y/N]',{exact:false}).waitFor();
   assert.equal(await cardTerminal.getAttribute('data-selected'),'false');
   assert.equal(await running.getByRole('progressbar').getAttribute('value'),'0.4');
   assert(await running.getByText('Выполнено шагов: 4 из 10',{exact:true}).isVisible());
   assert.equal(await terminal.evaluate(node=>getComputedStyle(node).paddingInlineStart),'16px');
   assert.equal(await terminal.getAttribute('data-selected'),'false');
   await terminal.click();
   const input=terminal.locator('.xterm-helper-textarea');
   await input.press('y');await page.waitForFunction(()=>window.bootstrapHostData.inputs===1);
   assert.equal(await terminal.getAttribute('data-selected'),'true');
   await terminal.evaluate(node=>window.focusedBootstrapTerminal=node);
   if(appearance==='tileGrid'){
    await page.emulateMedia({colorScheme:colorScheme==='light'?'dark':'light'});
    await page.emulateMedia({colorScheme});
   }
   assert(await terminal.evaluate(node=>node===window.focusedBootstrapTerminal&&node.contains(document.activeElement)));
   assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
   await running.screenshot({path:`${output}/${host}-${name}-running.png`});
   await running.getByRole('button',{name:'Остановить',exact:true}).click();
   assert.equal(await terminal.getAttribute('data-selected'),'false');
   const failed=page.locator('.bootstrap-history-row').filter({has:page.locator('[aria-controls="bootstrap-history-failed"]')});
   await failed.locator('.item').click();
   const empty=failed.locator('.terminal-host');
   await empty.getByText('Вывод этого запуска недоступен',{exact:true}).waitFor();
   assert.equal(Math.round((await empty.boundingBox()).height),68);
   assert.equal(await empty.locator('.bootstrap-placeholder').evaluate(node=>getComputedStyle(node).paddingInlineStart),'16px');
   assert.equal(await empty.getByText('Пример вывода',{exact:false}).count(),0);
   const repeat=failed.getByRole('button',{name:'Повторить',exact:true});
   const actions=await failed.locator('.bootstrap-history-actions').boundingBox(),disclosure=await failed.locator('.bootstrap-technical').boundingBox();
   assert(actions.y>=(await empty.boundingBox()).y+68&&disclosure.y>=actions.y+actions.height+6);
   await failed.screenshot({path:`${output}/${host}-${name}-missing-output.png`});
   await repeat.press('Enter');
   await page.waitForFunction(()=>window.bootstrapHostCalls.some(call=>call.name==='panel_repeat_bootstrap'));
   const requests=await page.evaluate(()=>window.bootstrapHostCalls.filter(call=>call.name==='panel_repeat_bootstrap'));
   assert.equal(requests.length,1);assert.equal(requests[0].args.taskID,'failed');assert.match(requests[0].args.requestID,/^[a-f0-9-]{36}$/);
   await page.evaluate(()=>{
    const state=window.bootstrapHostData.state;
    const failed=window.bootstrapHostTasks[1],context=failed.context;
    state.builds=[{id:'history-build-fixture',actionKey:'operation.build',createdAt:'2026-11-16T14:31:00Z',
     context,status:'succeeded',phase:'complete',parameters:{operation:'build',configuration:'Debug',scheme:'DemoApp',destinationID:'fixture-device'},destinationName:'iPhone 17'}];
    state.runs=[{id:'history-ci-fixture',createdAt:'2026-11-16T14:26:00Z',status:'failed',
     branch:'feature/infrastructure-and-dependency-registry',plan:'UI Smoke',pipelineID:2841,
     gitlabURL:'https://gitlab.example.invalid/pipelines/2841',jobs:[{name:'UI Smoke',status:'failed',allowFailure:false,url:''}]}];
    document.dispatchEvent(new Event('visibilitychange'));
   });
   const history=page.locator('.history-card'),viewport=history.locator('.history-viewport');
   const build=history.locator('[aria-controls="history-build-history-build-fixture"]');
   const ci=history.locator('[aria-controls="history-run-history-ci-fixture"]');
   await build.getByText('Debug · iPhone 17',{exact:true}).waitFor();
   assert(await viewport.evaluate(node=>node.scrollWidth<=node.clientWidth+1));
   await build.press('Enter');
   await history.getByText('Сборка завершилась',{exact:true}).waitFor();
   await ci.click();
   assert.equal(await ci.getAttribute('aria-expanded'),'true');
   assert.deepEqual(errors,[]);
   await history.getByRole('link',{name:/^GitLab\b/}).waitFor();
   assert.equal(await build.getAttribute('aria-expanded'),'false');
   assert.equal(await history.locator(':scope > .retro-scrollbar').isVisible(),appearance!=='tileGrid');
   assert.equal(await ci.evaluate(node=>getComputedStyle(node).borderTopLeftRadius),appearance==='tileGrid'?'8px':'0px');
   await history.screenshot({path:`${output}/${host}-${name}-mixed-history.png`});
   assert.deepEqual(errors,[]);
   console.log(`PASS Bootstrap ${host} ${name} at 100% / 320 and 440 px`);
  }finally{await page.close();}
 }
}
