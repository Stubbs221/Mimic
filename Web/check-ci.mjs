// Created by Василий Маслов on 06.10.2026.
import assert from 'node:assert/strict';
import {readFile,mkdir} from 'node:fs/promises';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';
import {build} from 'esbuild';
const require=createRequire(import.meta.url);
const {chromium}=require(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const html=await readFile(new URL('../Sources/MimicMCP/Resources/panel.html',import.meta.url),'utf8');
const compactOnly=process.argv.includes('--compact-only');
const extendedOnly=process.argv.includes('--extended-only');
const repairOnly=process.argv.includes('--connection-repair-only');
const actionCardsOnly=process.argv.includes('--action-cards-only');
const codexFixture=compactOnly||extendedOnly||repairOnly||actionCardsOnly?await codexFixtureHTML(html):html;
const server=createServer((request,response)=>{response.setHeader('Content-Type','text/html');response.end(request.url==='/codex'?codexFixture:html);});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const output='/private/tmp/Mimic-ci-previews';await mkdir(output,{recursive:true});
const browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});
const now=new Date(),startedAt=new Date(now.getTime()-120000).toISOString();
const normal={id:'pipeline.123',scopeID:'fixture:272:1',checkout:'/fixture',accountUsername:'me',gitlabURL:'https://gitlab.example.invalid/pipelines/123',pipelineID:123,displayID:'#123',branch:'feature/me/CI-123-compact-panel',status:'running',createdAt:startedAt,startedAt,duration:120,runningJobs:['ui-tests-functional-ios-iPad'],completed:4,total:8,complete:true,waitingForManual:false,updatedAt:now.toISOString(),stale:false};
const worst={...normal,checkout:'/MobilePlatformInfrastructure',branch:'feature/infrastructure/dependency-registry-bootstrap-diagnostics',runningJobs:['functional-tests-iPad-simulator-dependency-registry-recovery'],completed:10001,total:20002,failedChecks:[{id:42,name:'required-ui-tests',url:'https://gitlab.example.invalid/jobs/42'}],analysisPrompt:'Analyze exact pipeline 123 remote-sha'};
const second={...normal,id:'pipeline.122',pipelineID:122,displayID:'#122',gitlabURL:'https://gitlab.example.invalid/pipelines/122',status:'success',runningJobs:[],completed:8};
try{
 if(actionCardsOnly)await verifyExtendedCI(browser,`http://127.0.0.1:${server.address().port}`,false,true);
 else if(repairOnly)await verifyExtendedCI(browser,`http://127.0.0.1:${server.address().port}`,true);
 else if(extendedOnly)await verifyExtendedCI(browser,`http://127.0.0.1:${server.address().port}`);
 else if(compactOnly)await verifyCompactR5(browser,`http://127.0.0.1:${server.address().port}`);
 else{
 const page=await browser.newPage({viewport:{width:440,height:1050}}),errors=[];page.on('pageerror',error=>errors.push(error.message));
 await page.goto(`http://127.0.0.1:${server.address().port}/?preview=1`);await page.waitForFunction(()=>!!window.mimicCIFixture);
 const card=page.locator('.panel-block[data-block="ci"]'),summary=card.locator(':scope > .block-summary');
 const set=value=>page.evaluate(value=>window.mimicCIFixture.set(value),value);
 const runs=values=>page.evaluate(values=>window.mimicCIFixture.setRuns(values),values);
 const mode=value=>page.evaluate(value=>window.mimicCIFixture.mode(value),value);
 for(const width of [360,440,480,520])for(const colorScheme of ['light','dark'])for(const reducedMotion of ['reduce','no-preference'])for(const contrast of ['more','no-preference']){
  await page.setViewportSize({width,height:1050});await page.emulateMedia({colorScheme,reducedMotion,contrast});await runs([worst,second]);
  for(const size of ['mini','full']){
   await mode(size);const count=size==='full'&&width>=480?2:1;assert.equal(await summary.locator('.ci-run').count(),count);
   const progress=summary.locator('.ci-compact-progress').first();assert.equal(await progress.getAttribute('aria-valuenow'),'50');assert.equal(Math.round((await progress.boundingBox()).height),4);
   assert.equal(await summary.locator('.ci-compact-count').first().innerText(),'10001/20002');assert.equal(await summary.locator('.ci-compact-branch').first().getAttribute('aria-label'),worst.branch);
   assert.equal(Math.round((await card.boundingBox()).height),160);assert(await card.evaluate(node=>node.scrollWidth<=node.clientWidth+1));
   assert(await summary.evaluate(node=>node.getBoundingClientRect().bottom<=node.parentElement.getBoundingClientRect().bottom-10));
   const footers=await summary.locator('.ci-context-row').evaluateAll(nodes=>nodes.map(node=>({bottom:node.getBoundingClientRect().bottom,runBottom:node.parentElement.getBoundingClientRect().bottom,top:node.getBoundingClientRect().top,branchBottom:node.parentElement.querySelector('.ci-compact-branch').getBoundingClientRect().bottom})));
   for(const footer of footers){assert(Math.abs(footer.runBottom-footer.bottom-8)<1,JSON.stringify({width,colorScheme,reducedMotion,contrast,size,footer}));assert(footer.top>=footer.branchBottom+3);}
   if(count===2)assert(Math.abs(footers[0].bottom-footers[1].bottom)<1);
   if(reducedMotion==='reduce')assert.equal(await progress.locator('div').evaluate(node=>getComputedStyle(node).transitionDuration),'0s');
  }
  if(width===520&&reducedMotion==='reduce'&&contrast==='no-preference')await page.screenshot({path:`${output}/ci-${colorScheme}.png`});
 }
 await runs([normal,second]);await mode('full');
 const gitlab=summary.locator('.ci-gitlab').first();assert.equal(await gitlab.getAttribute('href'),normal.gitlabURL);
 const iconBox=await gitlab.boundingBox();assert.equal(iconBox.width,28);assert.equal(iconBox.height,28);
 assert(await gitlab.evaluate(node=>Array.from(node.querySelectorAll('path')).every(path=>getComputedStyle(path).fill===getComputedStyle(node).color)));
 await gitlab.evaluate(node=>node.addEventListener('click',event=>event.preventDefault(),{once:true,capture:true}));await gitlab.click();
 assert.equal(await card.locator('.block-title').getAttribute('aria-expanded'),'false');
 await mode('mini');await set({...normal,runningJobs:['first','second']});assert.equal(await summary.locator('.ci-context-label').getAttribute('data-mimic-tooltip'),'first\nsecond');
 await set({...worst,startedAt:'2025-01-15T11:15:00Z',duration:999999,complete:false,stale:true});
 assert.equal(await summary.locator('.ci-compact-progress').getAttribute('aria-valuenow'),null);assert.equal(await summary.locator('.ci-compact-count').innerText(),'—');assert(await summary.locator('.ci-compact-stale').isVisible());
 assert(await summary.evaluate(node=>node.getBoundingClientRect().bottom<=node.parentElement.getBoundingClientRect().bottom-10));
 await set({...normal,status:'pending',startedAt:null,duration:null,runningJobs:[],completed:null,total:null,complete:false});assert((await summary.locator('.ci-context-row .ci-compact-timing').innerText()).includes('—'));
 await set({...normal,status:'failed',firstFailedJob:'functional-ios-iPad',runningJobs:[],duration:123,completed:8});assert(!await summary.locator('.ci-compact-progress').isVisible());assert((await summary.locator('.ci-context-label').innerText()).includes('functional-ios-iPad'));
 // Completed runs keep the same insets without reserving an empty progress row.
 await set({...normal,status:'success',runningJobs:[],duration:123,finishedAt:'2025-01-15T11:17:03Z'});
 const geometry=await summary.locator('.ci-run-card').evaluate(node=>{
  const box=node.getBoundingClientRect(),heading=node.querySelector('.ci-run-heading').getBoundingClientRect(),branch=node.querySelector('.ci-compact-branch').getBoundingClientRect(),timing=node.querySelector('.ci-context-row .ci-compact-timing').getBoundingClientRect(),footer=node.querySelector('.ci-context-row').getBoundingClientRect();
  return {left:heading.left-box.left,top:heading.top-box.top,timingGap:timing.top-branch.bottom,bottom:box.bottom-footer.bottom};
 });
 assert(Math.abs(geometry.left-8)<1&&Math.abs(geometry.top-8)<1&&Math.abs(geometry.bottom-8)<1,JSON.stringify(geometry));
 assert(geometry.timingGap>=0,JSON.stringify(geometry));
 // Independent analysis captures the exact run, stays pending across polling and never opens Extended.
 await page.setViewportSize({width:520,height:1050});await page.emulateMedia({reducedMotion:'reduce'});await mode('full');
 const failedA={...normal,failedChecks:[{id:7,name:'required',url:'https://gitlab.example.invalid/jobs/7'}],analysisPrompt:'selected pipeline 123 remote-sha'};
 const failedB={...second,status:'failed',firstFailedJob:'required-b',analysisPrompt:'selected pipeline 122 remote-sha-b'};
 await runs([failedA,failedB]);await page.evaluate(()=>window.mimicCIFixture.analysis(350));
 assert.equal(await summary.locator('.ci-ai').first().evaluate(node=>getComputedStyle(node).color),await summary.locator('.ci-compact-status').first().evaluate(node=>getComputedStyle(node).color));
 assert.notEqual(await summary.locator('.ci-ai').first().evaluate(node=>getComputedStyle(node).backgroundColor),'rgba(0, 0, 0, 0)');
 const ai=summary.locator('.ci-ai').nth(1);assert.equal(Math.round((await ai.boundingBox()).height),28);
 await ai.focus();await page.keyboard.press('Enter');await page.keyboard.press('Enter');
 await runs([failedB,failedA]);
 await page.waitForFunction(()=>JSON.parse(window.mimicCIFixture.sent()||'{}').identity?.endsWith(':pipeline.122')&&JSON.parse(window.mimicCIFixture.sent()).mode==='repairAndPush');
 assert.equal(await page.evaluate(()=>window.mimicCIFixture.analysisCount()),1);
 assert.equal(await card.locator('.block-title').getAttribute('aria-expanded'),'false');
 await page.evaluate(()=>window.mimicCIFixture.analysis(0,true));await summary.locator('.ci-ai').first().click();
 assert((await summary.locator('.ci-ai-message').first().innerText()).includes('Не удалось'));
 await page.evaluate(()=>window.mimicCIFixture.analysis(0,false));
 await runs([normal,second]);assert.equal(await summary.locator('.ci-ai').count(),0);
 // A shared remote scope in another checkout must not inherit an in-flight button or its notice.
 await runs([failedA]);await page.evaluate(()=>window.mimicCIFixture.analysis(200));await summary.locator('.ci-ai').click();
 await runs([{...failedA,checkout:'/other-checkout'}]);assert.equal(await summary.locator('.ci-ai-message').count(),0);
 await page.waitForTimeout(250);assert.equal(await summary.locator('.ci-ai-message').count(),0);
 await page.evaluate(()=>window.mimicCIFixture.analysis(0));
 await runs([{...failedA,analysisPrompt:null},second]);await summary.locator('.ci-ai').click();
 assert.equal(JSON.parse(await page.evaluate(()=>window.mimicCIFixture.sent())).mode,'repairAndPush');
 // The context/count row precedes its progress bar and shares its horizontal edges.
 await runs([worst,second]);
 const alignment=await summary.locator('.ci-run-card').first().evaluate(node=>{const a=node.querySelector('.ci-progress-caption').getBoundingClientRect(),b=node.querySelector('.ci-compact-progress').getBoundingClientRect();return{left:a.left-b.left,right:a.right-b.right,gap:b.top-a.bottom};});
 assert(Math.abs(alignment.left)<1&&Math.abs(alignment.right)<1&&alignment.gap>=0&&alignment.gap<=4,JSON.stringify(alignment));
 await page.screenshot({path:output+'/ci-analysis-full.png'});
 await set(null);assert.equal(await summary.innerText(),'Нет прогонов');
 await page.evaluate(()=>window.mimicCIFixture.configured(false));
 for(const width of [360,520])for(const colorScheme of ['light','dark'])for(const size of ['mini','full','expanded']){
  await page.setViewportSize({width,height:1050});await page.emulateMedia({colorScheme});await mode(size);
  const setup=card.locator(size==='expanded'?'.block-content .ci-setup':'.block-summary .ci-setup');
  const add=setup.getByRole('button',{name:'Добавить токен',exact:true});assert(await add.isVisible());
  const frame=await add.boundingBox(),tile=await card.boundingBox();assert(frame.x>=tile.x&&frame.x+frame.width<=tile.x+tile.width+1&&frame.y+frame.height<=tile.y+tile.height+1,JSON.stringify({width,colorScheme,size,frame,tile}));
  await add.click();assert.equal(await page.evaluate(()=>window.mimicCIFixture.lastSetup()),'credentials');
  assert.equal(await card.locator('.block-title').getAttribute('aria-expanded'),String(size==='expanded'));
  await page.screenshot({path:`${output}/ci-setup-${width}-${colorScheme}-${size}.png`});
 }
 await page.evaluate(()=>window.mimicCIFixture.configured(true));await mode('mini');
 assert.equal(await card.locator('.block-summary .ci-setup').count(),0);
 assert.equal(await summary.innerText(),'Нет прогонов');

 await runs([normal,second]);await mode('full');
 const selectedButton=summary.locator('.ci-run').nth(1);await selectedButton.focus();await runs([second,normal]);assert.equal(await page.evaluate(()=>document.activeElement.dataset.ciIdentity),'fixture:272:1:pipeline.122');
 await runs([normal,second]);await summary.locator('.ci-run').nth(1).click();
 assert.equal(await card.locator('.block-title').getAttribute('aria-expanded'),'true');await page.waitForFunction(()=>document.querySelector('.ci-inspection-body')?.textContent.includes('Fixture commit'));
 assert((await card.locator('.ci-expanded-summary').innerText()).includes('#122'));
 await runs([normal,{...second,id:'pipeline.121',pipelineID:121,displayID:'#121'}]);assert((await card.locator('.ci-expanded-summary').innerText()).includes('#122'));assert.equal(await card.locator('.ci-run-choices button').count(),2);
 await page.keyboard.press('Escape');assert.equal(await card.locator('.block-title').getAttribute('aria-expanded'),'false');
 await set(normal);await card.locator('.block-title').focus();await page.keyboard.press('Enter');
 const backToRuns=card.getByRole('button',{name:'Последние прогоны',exact:true});
 const showRun=async id=>{
  if(await backToRuns.isVisible())await backToRuns.click();
  await card.locator('.ci-run-choices button[aria-label^="#'+id+' "]').click();
 };
 await showRun(123);
 const clock=card.locator('.ci-expanded-summary .ci-compact-elapsed'),beforeClock=await clock.innerText();await page.waitForFunction(before=>document.querySelector('.ci-expanded-summary .ci-compact-elapsed')?.textContent!==before,beforeClock,{timeout:5000});assert.notEqual(await clock.innerText(),beforeClock);
 // A slow reply for A must not replace B after switching. Fixture-only transport has no real CI side effects.
 const inspect=value=>({summary:value,loadState:'loaded',jobs:[],bridges:[],commitTitle:'Details '+value.pipelineID});
 await page.evaluate(({a,b})=>{window.mimicCIFixture.details('fixture:272:1:pipeline.123',a,700);window.mimicCIFixture.details('fixture:272:1:pipeline.122',b,0);},{a:inspect(normal),b:inspect(second)});
 await runs([normal,second]);for(const id of [122,123,122])await showRun(id);
 await page.waitForFunction(()=>document.querySelector('.ci-inspection-body')?.textContent.includes('Details 122'));await page.waitForTimeout(850);assert((await card.locator('.ci-expanded-summary').innerText()).includes('#122'));assert(!await card.locator('.ci-inspection-body').innerText().then(value=>value.includes('Details 123')));
 await page.screenshot({path:`${output}/ci-details.png`});
 await page.keyboard.press('Escape');await mode('full');await page.emulateMedia({forcedColors:'active'});await set(normal);assert.equal(await summary.locator('.ci-compact-progress').getAttribute('role'),'progressbar');
 await page.emulateMedia({forcedColors:'none'});await mode('expanded');
 if(await backToRuns.isVisible())await backToRuns.click();
 const launchToggle=card.locator('.tool-choice[data-kind="uiTests"]');await launchToggle.click();
 const branchTrigger=card.locator('.ci-launch-form:not([hidden]) .ci-branch-trigger');await branchTrigger.waitFor();
 await page.waitForFunction(()=>document.querySelector('.ci-launch-form:not([hidden]) .ci-branch-trigger')?.textContent.includes('feature/mcp'));
 await branchTrigger.click();const popup=card.locator('.ci-branch-popover:popover-open'),query=popup.getByRole('searchbox');
 await page.evaluate(()=>{window.mimicCIFixture.branches('slow',['old-result'],700);window.mimicCIFixture.branches('fast',['develop']);});
 await query.fill('slow');await page.waitForTimeout(300);await query.fill('fast');
 await popup.getByRole('button',{name:'develop',exact:true}).waitFor();await page.waitForTimeout(500);
 assert.equal(await popup.getByRole('button',{name:'old-result',exact:true}).count(),0);
 assert((await branchTrigger.innerText()).includes('feature/mcp'));
 await popup.getByRole('button',{name:'develop',exact:true}).click();assert((await branchTrigger.innerText()).includes('develop'));
 const closeLaunch=card.locator('.ci-launch-form:visible').getByRole('button',{name:'Закрыть',exact:true});
 await closeLaunch.click();await launchToggle.click();assert((await branchTrigger.innerText()).includes('develop'));
 await branchTrigger.click();await query.press('Escape');assert.equal(await popup.count(),0);assert(await branchTrigger.evaluate(node=>document.activeElement===node));
 await closeLaunch.click();await showRun(123);
 assert.equal(await card.locator('.ci-expanded-summary .ci-run-id').innerText(),'#123');
 await backToRuns.click();assert.equal(await card.locator('.ci-expanded-summary').isVisible(),false);
 // Expanded analysis is an explicit alternative; the compact action defaults to repairAndPush.
 const selectedFailure={...failedA,id:'pipeline.777',pipelineID:777,displayID:'#777',status:'failed'};
 await page.evaluate(value=>{window.mimicCIFixture.details('fixture:272:1:pipeline.777',{summary:value,loadState:'loaded',jobs:[{id:7,name:'required',status:'failed',allowFailure:false,url:'https://ci.example.invalid/jobs/7'}],bridges:[]});window.mimicCIFixture.setRuns([value]);},selectedFailure);
 await mode('expanded');
 await showRun(777);
 const alternatives=card.locator('.ci-repair-actions');await alternatives.waitFor();
 assert.equal(await alternatives.locator('button svg').count(),2);
 await alternatives.getByRole('button',{name:'Просто разобрать',exact:true}).click();
 assert.equal(JSON.parse(await page.evaluate(()=>window.mimicCIFixture.sent())).mode,'analyze');
 await card.locator('.ci-repair-job input[type=checkbox]').uncheck();
 assert.equal(await alternatives.locator('button:disabled').count(),2);
 await card.locator('.ci-repair-job input[type=checkbox]').check();
 await page.screenshot({path:output+'/ci-repair-expanded.png'});
 assert.deepEqual(errors,[]);console.log('PASS: CI run reading, repair and analysis, branch selection, retained draft, late replies and direct links at 100%');
 }
}finally{await browser.close();server.close();}

/** Keep production CSS and the real Codex transport, with only the SDK host replaced. */
async function codexFixtureHTML(packaged){
 const sdk=`
 export class App {
  constructor(){window.ciHarness.sdk=this;}
  async connect(){}
  getHostContext(){return {};}
  getHostCapabilities(){return {};}
  async updateModelContext(){}
  async callServerTool({name,arguments:args}){return window.ciHarness.call(name,args);}
  async openLink({url}){window.ciHarness.links.push(url);}
 }
 export class OpenAIExtensions {
  message={send:async({content})=>{window.ciHarness.messages.push(content[0].text);if(window.ciHarness.sendFails)throw new Error('fixture unavailable');}};
  modelContext={update:async()=>{}};
 }
 export function applyDocumentTheme(){}
 export function applyHostStyleVariables(){}
 `;
 const bundle=await build({entryPoints:[new URL('./panel.ts',import.meta.url).pathname],bundle:true,write:false,format:'iife',
  plugins:[{name:'fixture-host',setup(api){
   api.onResolve({filter:/^(@modelcontextprotocol\/ext-apps|@openai\/mcp-extensions\/app)$/},()=>({path:'host',namespace:'fixture'}));
   api.onLoad({filter:/.*/,namespace:'fixture'},()=>({contents:sdk,loader:'js'}));
  }}]});
 return packaged.slice(0,packaged.lastIndexOf('<script>'))+'<script>'+bundle.outputFiles[0].text.replaceAll('</script','<\\/script')+'</script></body></html>';
}

async function verifyCompactR5(browser,url){
 const themes=[['light','tileGrid','light'],['dark','tileGrid','dark'],['win95','windows95','light'],['xp','windowsXP','light']];
 const running={...normal,branch:worst.branch,runningJobs:worst.runningJobs,completed:4,total:6};
 const failed={...second,status:'failed',finishedAt:now.toISOString(),firstFailedJob:'Unit Tests',failedChecks:[{id:7,name:'Unit Tests',url:'https://gitlab.example.invalid/jobs/7'}]};
 for(const host of ['codex','opencode'])for(const [name,appearance,colorScheme] of themes)for(const size of ['mini','full']){
  const page=await browser.newPage({viewport:{width:size==='mini'?360:560,height:750},colorScheme,deviceScaleFactor:1,reducedMotion:'reduce'});
  const errors=[];page.on('pageerror',error=>errors.push(error.message));page.setDefaultTimeout(5000);
  try{
   await page.addInitScript(({host,appearance,slots,runs})=>{
    const calls=[],links=[],messages=[];
    const state={context:{checkoutId:'/fixture',branch:'main',sha:'fixture',xcode:'/fixture/Developer',profileID:null,profileRevision:null},
     actions:[],tasks:[],runs:[],builds:[],queue:[],jenkinsConfigured:true,ciConfigured:true,ciSummaries:runs,
     codexAppearance:{version:1,revision:0,selection:appearance},workspace:{drafts:{}},
     layout:{version:1,revision:1,rows:[{id:'039AA5C4-FE10-414F-9828-0697EE012C5C',slots}]}};
    let pending=null;
    async function call(name,args){
     calls.push({name,args});
     if(name==='get_state'||name==='open_panel')return {content:[],structuredContent:structuredClone(state)};
     let result={};
     if(name==='panel_poll_state')result={changed:true,revision:'fixture',state:structuredClone(state)};
     if(name==='panel_build_control'&&args.operation==='get')result={
      developerDirectory:state.context.xcode,draft:{operation:'build',backend:'cli',scheme:'',configuration:'',destinationID:'',testPlan:'',testIdentifiers:[],workspaceTab:''}
     };
     if(name==='panel_prepare_ci_request'){
      await new Promise(resolve=>setTimeout(resolve,150));
      pending={sessionID:args.requestID,prompt:args.identity};
     }
     if(name==='panel_ci_delivery'){result=args.canSend?pending:null;if(result)pending=null;}
     return {content:[],_meta:{'mimic/private':result}};
    }
    const harness={state,calls,links,messages,call,refresh(){
     if(host==='opencode'){harness.visible(false);harness.visible(true);}
     else harness.sdk.ontoolresult({structuredContent:structuredClone(state)});
    }};
    window.ciHarness=harness;
    if(host==='opencode')window.mimicOpenCode={
     call,sendMessage:async message=>{messages.push(message);return 'sent';},
     openLink:async link=>links.push(link),onVisibility:callback=>{harness.visible=callback;queueMicrotask(()=>callback(true));}
    };
   },{host,appearance,slots:size==='mini'?['ci','ai']:['ci'],runs:[running,second]});
   await page.goto(url+'/'+host);
   const card=page.locator('.panel-block[data-block=ci]'),summary=card.locator(':scope > .block-summary');
   const link=summary.locator('.ci-gitlab').first();
   const run=summary.locator('.ci-run-card').first();
   const progress=run.getByRole('progressbar');
   const update=fields=>page.evaluate(fields=>{Object.assign(window.ciHarness.state,fields);window.ciHarness.refresh();},fields);
   await link.waitFor();
   assert.equal(await summary.locator('.ci-run-card').count(),size==='full'?2:1);
   assert.equal(Math.round((await card.boundingBox()).height),160);
   assert.equal(await progress.getAttribute('aria-valuenow'),'67');
   assert.equal(await run.locator('.ci-compact-count').innerText(),'4/6');
   assert.equal(await run.locator('.ci-compact-branch').getAttribute('aria-label'),running.branch);
   assert.equal(await progress.evaluate(el=>Number(el.style.getPropertyValue('--progress-fraction'))),4/6);
   const geometry=await run.evaluate(root=>{
    const rect=selector=>root.querySelector(selector).getBoundingClientRect();
    return {track:rect('.ci-compact-progress').height,group:rect('.ci-progress-group').height,
     gap:rect('.ci-context-row').top-rect('.ci-compact-progress').bottom,
     left:rect('.ci-compact-progress').left-rect('.ci-progress-caption').left};
   });
   const expectedGap=appearance==='windows95'?13:appearance==='windowsXP'?6:7;
   assert(geometry.track===(appearance==='tileGrid'?4:13)&&geometry.group>=geometry.track&&geometry.gap===expectedGap&&geometry.left===0,JSON.stringify(geometry));
   const iconBox=await link.boundingBox();assert.equal(iconBox.width,28);assert.equal(iconBox.height,28);
   const evidence=process.env.MIMIC_CI_RENDER_DIR;
   if(evidence)await card.screenshot({path:`${evidence}/${host}-${name}-${size}.png`});
   await link.focus();await page.keyboard.press('Space');
   await page.waitForFunction(expected=>window.ciHarness.links.at(-1)===expected,running.gitlabURL);
   assert.equal(await card.locator('.block-title').getAttribute('aria-expanded'),'false');
   await page.setViewportSize({width:320,height:750});
   await page.waitForFunction(()=>document.querySelectorAll('[data-block=ci] .ci-run-card').length===1);
   assert.equal(await card.evaluate(node=>node.scrollWidth<=node.clientWidth+1&&node.offsetHeight===160),true);
   assert.equal(await link.isVisible(),true);
   await page.setViewportSize({width:size==='mini'?360:560,height:750});
   await page.waitForFunction(count=>document.querySelectorAll('[data-block=ci] .ci-run-card').length===count,size==='full'?2:1);
   await link.evaluate(node=>window.ciHarness.focusedRunLink=node);
   await update({ciSummaries:[{...running,completed:5},second]});
   await run.getByText('5/6',{exact:true}).waitFor();
   assert(await link.evaluate(node=>node===window.ciHarness.focusedRunLink&&node===document.activeElement));
   await update({ciSummaries:[{...running,complete:false,runningJobs:[]},second]});
   await run.getByText('Ожидаем данные проверок').waitFor();
   assert.equal(await progress.getAttribute('aria-valuenow'),null);
   assert.equal(await run.locator('.ci-compact-count').innerText(),'—');
   await update({ciSummaries:[failed,running]});
   const repair=run.locator('.ci-ai');await repair.waitFor();
   assert.equal(await progress.isVisible(),false);
   if(size==='full'){
    const footers=await summary.locator('.ci-context-row').evaluateAll(rows=>rows.map(row=>({
     footer:row.getBoundingClientRect().bottom,run:row.parentElement.getBoundingClientRect().bottom,
     grid:row.parentElement.parentElement.getBoundingClientRect().bottom
    })));
    assert(Math.abs(footers[0].footer-footers[1].footer)<1,JSON.stringify(footers));
   }
   if(evidence)await card.screenshot({path:`${evidence}/${host}-${name}-${size}-failed.png`});
   await repair.focus();await page.keyboard.press('Enter');await page.keyboard.press('Enter');
   await page.waitForFunction(()=>window.ciHarness.messages.some(value=>value.endsWith(':pipeline.122')));
   const calls=await page.evaluate(()=>window.ciHarness.calls.filter(call=>call.name==='panel_prepare_ci_request'));
   assert.equal(calls.length,1);assert.equal(calls[0].args.mode,'repairAndPush');
   assert.equal(calls[0].args.identity,'fixture:272:1:pipeline.122');
   assert.equal(await card.locator('.block-title').getAttribute('aria-expanded'),'false');
   await update({ciRepairs:[{id:'saved-request',mode:'repairAndPush',stage:'created',summary:failed,
    branch:failed.branch,sending:false,deliveryFailed:false,canResume:true,canStop:true,jobs:[]}]});
   await repair.getByText('Продолжить',{exact:true}).waitFor();
   const resumeBounds=await run.evaluate(node=>{
    const bounds=selector=>node.querySelector(selector).getBoundingClientRect();
    const button=bounds('.ci-ai'),icon=bounds('.ci-ai svg'),label=bounds('.ci-ai span'),gitLab=bounds('.ci-gitlab');
    return {leadingInset:icon.left-button.left,trailingInset:button.right-label.right,
     gapToGitLab:gitLab.left-button.right,runInset:node.getBoundingClientRect().right-gitLab.right};
   });
   assert(resumeBounds.leadingInset>=4&&resumeBounds.trailingInset>=4&&resumeBounds.gapToGitLab>=4&&resumeBounds.runInset>=8,JSON.stringify(resumeBounds));
   if(evidence)await card.screenshot({path:`${evidence}/${host}-${name}-${size}-resume.png`});
   await repair.press('Enter');
   await page.waitForFunction(()=>window.ciHarness.calls.some(call=>call.name==='panel_ci_control'&&call.args.sessionID==='saved-request'&&call.args.operation==='resume'));
   await update({ciRepairs:[]});
   await update({ciSummaries:[{...running,id:'jenkins.9',pipelineID:null,displayID:'Jenkins · #9',gitlabURL:null,jenkinsURL:'https://jenkins.example.invalid/queue/item/9',status:'queued',runningJobs:[],complete:false,startedAt:null,duration:null}]});
   await run.getByText('В очереди Jenkins').waitFor();
   assert.equal(await run.locator('.ci-gitlab').count(),0);
   assert.equal(await progress.getAttribute('aria-valuenow'),null);
   await update({ciSummaries:[],ciLoading:true});
   await summary.locator('.ci-skeleton').waitFor();
   await update({ciLoading:false});
   await summary.getByText('Нет прогонов').waitFor();
   await update({ciConfigured:false});
   await summary.getByRole('button',{name:'Добавить токен'}).click();
   await page.waitForFunction(()=>window.ciHarness.calls.some(call=>call.name==='panel_setup'&&call.args.operation==='credentials'));
   assert.equal(await card.locator('.block-title').getAttribute('aria-expanded'),'false');
   assert.equal(Math.round((await card.boundingBox()).height),160);
   assert.deepEqual(errors,[]);
   console.log('PASS CI R5 '+host+' '+name+' '+size+' at 100%');
  }finally{await page.close();}
 }
}

/** Exercise the real extended panel through both presentation transports. */
async function verifyExtendedCI(browser,url,repairOnly=false,actionCardsOnly=false){
 const themes=[['light','tileGrid','light'],['dark','tileGrid','dark'],['win95','windows95','light'],['xp','windowsXP','light']];
 const recent=Array.from({length:7},(_,i)=>({...normal,id:'pipeline.'+(123-i),pipelineID:123-i,displayID:'#'+(123-i),
  branch:worst.branch,gitlabURL:'https://gitlab.example.invalid/pipelines/'+(123-i),status:i?'success':repairOnly?'failed':'running',completed:4,total:6}));
 for(const host of ['codex','opencode'])for(const [name,appearance,colorScheme] of themes){
  const page=await browser.newPage({viewport:{width:440,height:950},colorScheme,deviceScaleFactor:1,reducedMotion:'reduce'});
  const errors=[];page.on('pageerror',error=>errors.push(error.message));page.setDefaultTimeout(6000);
  try{
   await page.addInitScript(({host,appearance,recent,repairOnly,actionCardsOnly})=>{
    const branch={id:'branch',title:'Удалённая ветка',kind:'branch',defaultValue:'',required:true};
    const action=(id,title,...params)=>({id,title,presentation:'form',remote:true,parameters:[branch,...params]});
    const parameter=(id,title,kind,defaultValue,choices)=>({id,title,kind,defaultValue,choices,required:kind==='choice'});
    const actions=[action('ui','UI-тесты',parameter('plan','План тестов','choice','SMOKE',['SMOKE','FUNCTIONAL'])),
     action('quality','Quality Gates',parameter('build','Сборка','boolean','false'),parameter('tests','Модульные тесты','boolean','false'),parameter('lint','Статический анализ','boolean','false')),
     action('beta','Beta',parameter('target','Продукт','choice','iOS',['iOS']),parameter('rebase','Rebase на ветку','text',''),
      parameter('upload','Firebase','choice','TRUE',['TRUE','FALSE']))];
    const calls=[],links=[],messages=[],state={context:{checkoutId:'/fixture',branch:'main',sha:'fixture',xcode:'/fixture/Developer',profileID:'fixture',profileRevision:'1'},
     actions,tasks:[],runs:[],builds:[],queue:[],jenkinsConfigured:true,ciConfigured:true,ciScopeID:recent[0].scopeID,ciAccount:'ci-operator',
     ciSummaries:recent.slice(0,2),codexAppearance:{version:1,revision:0,selection:appearance},workspace:{drafts:{},expanded:'ci'},
     interface:{version:1,bindings:[{role:'uiTests',actionID:'ui',fields:{branch:'branch',plan:'plan'}},
      {role:'qualityGates',actionID:'quality',fields:{branch:'branch',compile:'build',unit:'tests',lint:'lint'}},
      {role:'beta',actionID:'beta',fields:{branch:'branch',target:'target',rebase:'rebase',upload:'upload'}}]},
     layout:{version:1,revision:1,rows:[{id:'039AA5C4-FE10-414F-9828-0697EE012C5C',slots:['ci']}]}};
    if(actionCardsOnly){
     state.workspace.expanded=null;
     state.layout.rows=[
      {id:'039AA5C4-FE10-414F-9828-0697EE012C5C',slots:['uiTests','qualityGates']},
      {id:'049AA5C4-FE10-414F-9828-0697EE012C5C',slots:['beta']}
     ];
    }
    const harness={state,calls,links,messages,feedError:false,configError:false,submitStatus:'queued',feedPending:0,
     refresh(){if(host==='opencode'){harness.visible(false);harness.visible(true);}else harness.sdk.ontoolresult({structuredContent:structuredClone(state)});}};
    state.ciUnconfirmed=JSON.parse(sessionStorage.getItem('fixtureCIUnconfirmed')??'[]');
    if(repairOnly){
     state.ciConfigured=false;
     state.ciConnections={gitlab:{configured:false},jenkins:{configured:true,error:'Требуется доступ к токену'}};
     state.ciRepairs=[];
     recent[0].failedChecks=[
      {id:71,name:'Unit Tests',url:'https://gitlab.example.invalid/jobs/71'},
      {id:72,name:'UI checkout — проверка перехода между экранами на iPad',url:'https://gitlab.example.invalid/jobs/72'}
     ];
     harness.ready=()=>{state.ciConfigured=true;state.ciConnections={gitlab:{configured:true},jenkins:{configured:true}};harness.refresh();};
    }
    let requestPending;
    const failure=message=>({isError:true,content:[],structuredContent:{message,code:'unavailable'}});
    async function call(name,args){
     calls.push({name,args});
     if(name==='get_state'||name==='open_panel')return {content:[],structuredContent:structuredClone(state)};
     if(name==='get_task_diagnostic'){
      const task=state.tasks.find(item=>item.id===args.taskID);
      return {content:[],structuredContent:{task,text:'',outputUnavailable:true,truncated:false,analysisPrompt:'Контекст тестовой задачи'}};
     }
     if(name==='get_action_configuration'){
      if(harness.configError)return failure('Jenkins не вернул параметры запуска.');
      const selected=actions.find(action=>action.id===args.actionID);
      const server={build:'true',tests:'true',target:'iOS internal',upload:'FALSE'};
      const fields=Object.fromEntries(selected.parameters.map(p=>[p.id,{defaultValue:server[p.id]??p.defaultValue,
       choices:p.id==='target'?['iOS internal']:p.choices??[]}]));
      return {content:[],structuredContent:{context:state.context,fields}};
     }
     if(name==='list_remote_branches')return {content:[],structuredContent:{branches:['main','develop'].filter(branch=>branch.includes(args.query))}};
     if(name==='run_remote_action'){
      await new Promise(resolve=>setTimeout(resolve,100));
      const run={id:'server-run-'+state.runs.length,actionID:args.actionID,branch:args.parameters.branch,
       status:harness.submitStatus,createdAt:new Date().toISOString(),jobs:[],
       jenkinsQueueURL:'https://jenkins.example.invalid/queue/',
       jenkinsURL:harness.submitStatus==='queued'?'https://jenkins.example.invalid/queue/item/7/':null};
      state.runs.unshift(run);
      if(run.status==='unknown'){
       state.ciUnconfirmed.push({actionID:args.actionID,parameters:args.parameters});
       sessionStorage.setItem('fixtureCIUnconfirmed',JSON.stringify(state.ciUnconfirmed));
      }
      const requests=Number(sessionStorage.getItem('fixtureCILaunches')??0)+1;
      sessionStorage.setItem('fixtureCILaunches',String(requests));
      return {content:[],structuredContent:run};
     }
     let result={};
     if(name==='panel_prepare_ci_request'){
      const summary=recent.find(run=>run.scopeID+':'+run.id===args.identity);
      requestPending={sessionID:args.requestID,prompt:args.identity+' '+args.mode};
      state.ciRepairs=[{id:args.requestID,mode:args.mode,stage:'created',branch:summary.branch,sha:'12ab34cd',summary,sending:true,
       canResume:false,canStop:false,deliveryFailed:false,jobs:summary.failedChecks.filter(job=>args.selectedJobIDs.includes(job.id))}];
      harness.refresh();
      await new Promise(resolve=>setTimeout(resolve,120));
      result=requestPending??{sessionID:args.requestID};
     }
     if(name==='panel_ci_delivery'){
      result=args.canSend?requestPending??null:null;
      if(result)requestPending=undefined;
     }
     if(name==='panel_ci_delivery_result'&&state.ciRepairs?.[0]){
      Object.assign(state.ciRepairs[0],args.sent
       ?{sending:false,stage:'verification',canStop:true,canResume:false,deliveryFailed:false}
       :{sending:false,stage:'interrupted',canStop:false,canResume:true,deliveryFailed:true});
      harness.refresh();
     }
     if(name==='panel_ci_control'){
      const session=state.ciRepairs[0];
      if(args.operation==='resume'){
       requestPending={sessionID:session.id,prompt:session.summary.id+' '+session.mode};
       Object.assign(session,{sending:true,canResume:false,canStop:false,deliveryFailed:false});
      }else Object.assign(session,{stage:'interrupted',canStop:false,canResume:true});
      harness.refresh();
     }
     if(name==='panel_setup'&&harness.setupFailure)return failure('Закройте открытое окно подключений и повторите.');
     if(name==='panel_poll_state')result={changed:true,revision:'fixture',state:structuredClone(state)};
     if(name==='panel_get_ci_feed'){
      if(args.operation==='more')harness.feedPending=1;
      const loading=harness.feedPending>0;if(loading)harness.feedPending--;
      result={runs:recent.slice(0,loading?args.limit-3:args.limit),loading,hasMore:recent.length>args.limit,
       error:harness.feedError?'GitLab не ответил.':null,loadedAt:recent[0].startedAt,tracked:[{name:'Fixture User',username:'tracked'}]};
     }
     if(name==='panel_get_ci_details'){
      const summary=recent.find(run=>run.scopeID+':'+run.id===args.identity);
      result={summary,loadState:'loaded',gitlabURL:summary.gitlabURL,commitTitle:'Проверка навигации',sha:'fixture',
       jobs:[{id:7,name:'Очень длинное имя мобильной проверки из GitLab',stage:'test',status:'success',url:'https://gitlab.example.invalid/jobs/7',allowFailure:false}],
       bridges:[{id:8,name:'mobile / UI Tests',status:'running',url:'https://gitlab.example.invalid/pipelines/8',allowFailure:false}]};
     }
     if(name==='panel_build_control'&&args.operation==='get')result={developerDirectory:state.context.xcode,
      draft:{operation:'build',backend:'cli',scheme:'',configuration:'',destinationID:'',testPlan:'',testIdentifiers:[],workspaceTab:''}};
     return {content:[],_meta:{'mimic/private':result}};
    }
    harness.call=call;window.ciHarness=harness;
    if(host==='opencode')window.mimicOpenCode={call,sendMessage:async(value,newChat)=>{messages.push(value);harness.sentToNewChat=newChat;if(harness.sendFails)throw new Error('fixture unavailable');return 'sent';},
     openLink:async link=>links.push(link),onVisibility:callback=>{harness.visible=callback;queueMicrotask(()=>callback(true));}};
   },{host,appearance,recent,repairOnly,actionCardsOnly});
   await page.goto(url+'/'+host);
   const panel=page.locator('.panel-block[data-block=ci]>.block-content');
   const extended=panel.locator('.ci-inspection'),history=extended.locator('.ci-run-choices');
   const evidence=process.env.MIMIC_CI_RENDER_DIR;
   const save=async scene=>{if(evidence)await extended.screenshot({path:`${evidence}/${host}-${name}-${scene}.png`});};
   if(actionCardsOnly){
    await page.setViewportSize({width:560,height:900});
    const tile=kind=>page.locator(`.panel-block[data-block="${kind}"]`);
    const submit=kind=>tile(kind).locator('[data-action=ci-submit]');
    const kinds=['uiTests','qualityGates','beta'];
    const verifyBox=async (kind,full)=>{
     await tile(kind).locator(`[data-ci-full="${full}"]`).waitFor();
     await submit(kind).waitFor();
     await page.waitForFunction(kind=>!document.querySelector(`[data-block="${kind}"] [data-action=ci-submit]`).disabled,kind);
     assert.equal(Math.round((await tile(kind).boundingBox()).height),160);
     const action=await submit(kind).boundingBox(),card=await tile(kind).boundingBox();
     assert(action.y+action.height<=card.y+card.height,'launch stays inside at 100%');
     if(evidence)await tile(kind).screenshot({path:`${evidence}/${host}-${name}-${kind}-${full?'full':'mini'}.png`});
    };
    for(const kind of kinds)await verifyBox(kind,kind==='beta');
    for(const full of ['uiTests','qualityGates','beta']){
     await page.evaluate(({full,kinds})=>{
      const h=window.ciHarness;
      h.state.layout={...h.state.layout,revision:h.state.layout.revision+1,rows:[
       {...h.state.layout.rows[0],slots:kinds.filter(kind=>kind!==full)},
       {...h.state.layout.rows[1],slots:[full]}
      ]};
      h.refresh();
     },{full,kinds});
     for(const kind of kinds)await verifyBox(kind,kind===full);
    }
    const disclosure=async (reducedMotion,expected)=>{
     await page.emulateMedia({reducedMotion});
     const duration=await page.evaluate(()=>{
      const tile=document.querySelector('[data-block="uiTests"]'),title=tile.querySelector('.block-title');
      window.dispatchEvent(new PointerEvent('pointerdown'));
      title.click();
      return tile.querySelector('.block-content').getAnimations()[0]?.effect.getTiming().duration??0;
     });
     assert.equal(duration,expected);
     await tile('uiTests').locator('.block-title').press('Escape');
    };
    await disclosure('no-preference',appearance==='tileGrid'?200:0);
    await disclosure('reduce',appearance==='tileGrid'?125:0);
    await tile('uiTests').locator('.block-title').press('Enter');
    assert.equal(await tile('uiTests').locator('.block-content').evaluate(node=>node.getAnimations().length),0);
    await tile('uiTests').locator('.block-title').press('Escape');
    const ui=tile('uiTests'),parameters=ui.locator('.ci-action-parameter');
    await ui.locator('.ci-branch-trigger').press('Enter');
    await ui.getByRole('button',{name:'develop',exact:true}).click();
    await parameters.press('Enter');
    await ui.locator('.ci-action-parameters select').waitFor();
    await ui.locator('.ci-action-parameters select').press('Escape');
    await tile('qualityGates').locator('.ci-action-parameter').click();
    const gate=tile('qualityGates').getByRole('checkbox',{name:'Сборка'});
    await gate.setChecked(false);
    await gate.press('Escape');
    await submit('qualityGates').press('Enter');
    await tile('qualityGates').getByRole('link',{name:/Jenkins/}).waitFor();
    await submit('uiTests').press('Enter');
    await ui.getByRole('link',{name:/Jenkins/}).waitFor();
    await page.evaluate(()=>{
     const h=window.ciHarness,run=h.state.runs.find(item=>item.actionID==='ui');
     run.status='running';
     run.jobs=['success','failed','running','pending'].map((status,i)=>({status,name:'Check '+i,allowFailure:false,url:''}));
     h.refresh();
    });
    await ui.getByRole('progressbar').waitFor();
    assert.equal(await ui.getByRole('progressbar').getAttribute('aria-valuenow'),'50');
    const fill=ui.getByRole('progressbar').locator('span');
    assert.equal(await fill.evaluate(node=>getComputedStyle(node).transitionDuration),'0s');
    await page.emulateMedia({reducedMotion:'no-preference'});
    assert.equal(await fill.evaluate(node=>getComputedStyle(node).transitionDuration),appearance==='tileGrid'?'0.2s':'0s');
    await page.emulateMedia({reducedMotion:'reduce'});
    if(evidence)await ui.screenshot({path:`${evidence}/${host}-${name}-uiTests-running.png`});
    await tile('beta').locator('.ci-action-parameter').click();
    const firebase=tile('beta').getByLabel('Firebase',{exact:true});
    if(appearance==='tileGrid')await firebase.selectOption('TRUE');
    else{
     await firebase.press('Space');
     const i=page.locator('.retro-select-popup:not([hidden])').getByText('Загрузка включена',{exact:true});
     if(await i.count())await i.click();else await firebase.selectOption('TRUE');
    }
    await firebase.press('Escape');
    await page.evaluate(()=>window.ciHarness.submitStatus='unknown');
    await submit('beta').press('Enter');
    const posts=await page.evaluate(()=>window.ciHarness.calls.filter(call=>call.name==='run_remote_action'));
    assert.equal(posts.length,3);
    assert.equal(posts.find(call=>call.args.actionID==='ui').args.parameters.branch,'develop');
    assert.equal(posts.find(call=>call.args.actionID==='quality').args.parameters.build,'false');
    assert.equal(posts.find(call=>call.args.actionID==='beta').args.parameters.upload,'TRUE');
    await tile('beta').getByRole('link',{name:/Проверить очередь/}).waitFor();
    assert.equal(await tile('beta').locator('[data-action=ci-submit]').count(),0);
    assert.deepEqual(errors,[]);
    console.log('PASS standalone CI '+host+' '+name+' 100%');
    continue;
   }
   if(repairOnly){
    const connection=extended.locator('.ci-connections'),gitlab=connection.locator('[data-ci-provider=gitlab]'),jenkins=connection.locator('[data-ci-provider=jenkins]');
    await gitlab.getByText('Не подключено').waitFor();
    assert.equal(await connection.locator('input').count(),0);
    await save('connections');
    await gitlab.getByRole('button',{name:/Настроить/}).click();
    await page.waitForFunction(()=>window.ciHarness.calls.some(call=>call.name==='panel_setup'&&call.args.operation==='ciGitLab'));
    await page.evaluate(()=>window.ciHarness.setupFailure=true);
    await jenkins.getByRole('button',{name:/Запросить доступ/}).click();
    await jenkins.getByRole('alert').waitFor();
    assert.equal(await gitlab.getByRole('alert').count(),0);
    await page.evaluate(()=>{window.ciHarness.setupFailure=false;window.ciHarness.ready();});
    await gitlab.getByText('Подключено',{exact:true}).waitFor();
    const show=async id=>{await history.getByRole('button',{name:new RegExp('^#'+id+' ')}).click();};
    const back=()=>extended.getByRole('button',{name:'Последние прогоны',exact:true}).click();
    await show(123);
    await page.setViewportSize({width:320,height:950});
    const selection=extended.locator('.ci-repair-selection'),progress=extended.locator('.ci-repair-progress');
    const first=selection.getByRole('checkbox',{name:'Unit Tests',exact:true}),second=selection.getByRole('checkbox',{name:/UI checkout/});
    await first.waitFor();await first.press('Space');await second.press('Space');
    assert.equal(await selection.locator('button:disabled').count(),2);
    await second.press('Space');
    await page.evaluate(()=>window.ciHarness.refresh());
    assert.equal(await second.isChecked(),true);assert.equal(await first.isChecked(),false);
    assert(await second.evaluate(node=>document.activeElement===node));
    assert(await extended.evaluate(node=>node.scrollWidth<=node.clientWidth+1));
    await save('job-selection');
    await page.evaluate(()=>window.ciHarness.sendFails=true);
    await selection.getByRole('button',{name:'Просто разобрать',exact:true}).click();
    await progress.getByRole('alert').waitFor();
    const request=await page.evaluate(()=>window.ciHarness.calls.find(call=>call.name==='panel_prepare_ci_request').args);
    assert.equal(request.mode,'analyze');assert.deepEqual(request.selectedJobIDs,[72]);
    await save('delivery-error');
    await page.evaluate(()=>window.ciHarness.sendFails=false);
    await progress.getByRole('button',{name:'Проверить подключение'}).click();
    await progress.getByText('Локальная проверка',{exact:true}).waitFor();
    assert.equal(await progress.getByRole('button',{name:'Продолжить'}).count(),0);
    await page.evaluate(()=>{const h=window.ciHarness;h.state.ciRepairs[0].jobs[0].passed=24;h.refresh();});
    await progress.getByText(/Local PASS · 24/).waitFor();
    await save('verification');
    await back();await show(122);
    await extended.getByRole('heading',{name:'Проверки',exact:true}).waitFor();
    assert.equal(await progress.count(),0);
    await back();await show(123);await progress.getByRole('button',{name:'Остановить'}).click();
    await progress.getByRole('button',{name:'Продолжить'}).waitFor();
    await page.evaluate(()=>{const h=window.ciHarness;Object.assign(h.state.ciRepairs[0],{mode:'repairAndPush',stage:'pushed',commit:'34ab56cd',canResume:false});h.refresh();});
    await progress.getByText('Commit · 34ab56cd').waitFor();
    await progress.getByText(/Результат нового CI пока не подтверждён/).waitFor();
    assert.equal(await progress.getByRole('button').count(),0);
    await save('pushed');
    await page.evaluate(()=>{
     const h=window.ciHarness;
     h.state.tasks=[{id:'fixture-history',title:'Проверка проекта',status:'failed',createdAt:new Date().toISOString(),
      context:h.state.context,error:'Вывод задачи не сохранён.',terminalAvailable:false,diagnosticAvailable:true,canCancel:false}];
     h.refresh();
    });
    await page.locator('.panel-chrome').getByRole('button',{name:'История',exact:true}).click();
    const historyCard=page.locator('.history-card');
    await historyCard.getByRole('button',{name:/Проверка проекта/}).click();
    assert.equal(await historyCard.getByRole('button',{name:'Терминал',exact:true}).count(),0);
    await historyCard.getByRole('button',{name:'Разобрать ошибку',exact:true}).click();
    const editor=historyCard.locator('.bootstrap-diagnostic');
    await editor.getByText('Сохранён только контекст задачи.',{exact:false}).waitFor();
    const sendGroup=editor.locator('.diagnostic-actions').first(),utility=editor.locator('.diagnostic-utility');
    assert.equal(await utility.getByRole('button').count(),2);
    if(host==='opencode'){
     assert.deepEqual(await sendGroup.getByRole('button').allTextContents(),['Отправить в текущий чат OpenCode','Отправить в новый чат OpenCode']);
     const spacing=await editor.evaluate(node=>{
      const groups=node.querySelectorAll('.diagnostic-actions'),buttons=groups[0].querySelectorAll('button');
      return [buttons[1].getBoundingClientRect().top-buttons[0].getBoundingClientRect().bottom,
       groups[1].getBoundingClientRect().top-groups[0].getBoundingClientRect().bottom].map(Math.round);
     });
     assert.equal(spacing[0],6);assert(spacing[1]>=10);
     if(evidence)await editor.screenshot({path:`${evidence}/${host}-${name}-history-diagnostic.png`});
     await sendGroup.getByRole('button',{name:'Отправить в новый чат OpenCode'}).click();
     await page.waitForFunction(()=>window.ciHarness.sentToNewChat===true);
    }
    assert.deepEqual(errors,[]);
    console.log('PASS CI connection and repair '+host+' '+name+' 100%');
    continue;
   }
   await extended.getByRole('heading',{name:'GitLab',exact:true}).waitFor();
   await extended.getByRole('heading',{name:'Jenkins',exact:true}).waitFor();
   await page.evaluate(()=>{const h=window.ciHarness;h.state.ciConnections={gitlab:{configured:true},jenkins:{configured:true,error:'Требуется доступ к токену'}};h.refresh();});
   const credential=extended.getByRole('button',{name:'Перейти к подключению Jenkins'});
   await credential.waitFor();
   assert.equal(await extended.getByRole('button',{name:'Запустить UI-тесты',exact:true}).isEnabled(),false);
   await credential.click();
   const access=extended.getByRole('button',{name:'Запросить доступ · Jenkins',exact:true});
   assert(await access.evaluate(node=>document.activeElement===node));
   await page.evaluate(()=>{const h=window.ciHarness;delete h.state.ciConnections;h.refresh();});
   await credential.waitFor({state:'hidden'});

   const more=extended.getByRole('button',{name:'Показать ещё 3'});
   await more.waitFor();
   assert.equal(await history.getByRole('button').count(),3);
   await save('history');await more.click();
   await page.waitForFunction(()=>document.querySelectorAll('.ci-run-choices button').length===6);
   await extended.getByText('Отслеживаемые пользователи',{exact:true}).click();
   await extended.getByText('Fixture User · @tracked').waitFor();
   await page.setViewportSize({width:320,height:400});
   const runChoice=history.getByRole('button',{name:/^#123 /});
   await runChoice.focus();await runChoice.press('Enter');
   const overview=extended.getByRole('region',{name:'Сведения о прогоне · #123'});
   await overview.waitFor();
   assert(await overview.evaluate(node=>{
    const bounds=node.getBoundingClientRect(),track=node.querySelector('[role=progressbar]').getBoundingClientRect();
    const outline=getComputedStyle(node);
    const outset=parseFloat(outline.outlineWidth)+parseFloat(outline.outlineOffset);
    return node===document.activeElement&&node.matches(':focus-visible')&&bounds.top>=outset&&
     bounds.bottom+outset<=innerHeight&&outline.outlineStyle==='solid'&&bounds.bottom-track.bottom>=6;
   }));
   if(evidence)await page.screenshot({path:`${evidence}/${host}-${name}-details-focus.png`});
   await page.keyboard.press('Tab');
   assert(await extended.getByRole('link',{name:'Открыть прогон в GitLab'}).evaluate(node=>node===document.activeElement));
   await page.setViewportSize({width:440,height:950});
   await extended.getByRole('heading',{name:'Проверки'}).waitFor();
   await extended.getByText('mobile / UI Tests').waitFor();
   assert.equal(await extended.getByRole('progressbar').getAttribute('aria-valuenow'),'67');
   await extended.getByRole('link',{name:'Открыть прогон в GitLab'}).click();
   await page.waitForFunction(()=>window.ciHarness.links.at(-1)==='https://gitlab.example.invalid/pipelines/123');
   await page.setViewportSize({width:320,height:950});
   assert(await extended.evaluate(node=>node.scrollWidth<=node.clientWidth+1));
   await save('details');
   await page.evaluate(()=>window.ciHarness.feedError=true);
   await page.waitForTimeout(800);
   await extended.getByRole('button',{name:'Последние прогоны',exact:true}).click();
   await extended.getByText('Последние сохранённые данные',{exact:false}).waitFor();
   assert.equal(await history.getByRole('button').count(),6);
   await save('feed-error');
   await page.evaluate(()=>window.ciHarness.feedError=false);
   await extended.getByRole('button',{name:'Повторить загрузку',exact:true}).click();
   await extended.getByText('GitLab не ответил.').waitFor({state:'hidden'});
   const close=()=>extended.getByRole('button',{name:'Закрыть',exact:true}).click();
   for(const [kind,title] of [['qualityGates','Quality Gates'],['beta','Beta']]){
    await extended.getByRole('button',{name:title,exact:true}).click();
    const form=extended.locator('.ci-launch-form:visible');
    await form.locator('[data-action=ci-submit]:enabled').waitFor();
    if(kind==='qualityGates')assert.equal(await form.getByRole('checkbox',{name:'Сборка'}).isChecked(),true);
    else{
     await form.getByText('Продукт · iOS internal').waitFor();
     await form.getByText('Firebase · Без загрузки').waitFor();
     assert.equal(await form.locator('select').count(),0);
    }
    await save(kind);await close();
   }
   await page.evaluate(()=>window.ciHarness.configError=true);
   await extended.getByRole('button',{name:'Запустить UI-тесты',exact:true}).click();
   const form=extended.locator('.ci-launch-form:visible'),submit=form.locator('[data-action=ci-submit]');
   await form.getByText('Jenkins не вернул параметры запуска.').waitFor();
   assert.equal(await submit.isDisabled(),true);
   await save('launch-error');
   await page.evaluate(()=>window.ciHarness.configError=false);
   await form.getByRole('button',{name:'Повторить загрузку',exact:true}).click();
   await submit.waitFor();await page.waitForFunction(()=>!document.querySelector('[data-action=ci-submit]').disabled);
   const branch=form.locator('.ci-branch-trigger');await branch.click();
   const popup=form.getByRole('dialog',{name:'Удалённая ветка'});
   const search=popup.getByRole('searchbox');await search.fill('develop');
   const branchChoice=popup.getByRole('button',{name:'develop',exact:true});await branchChoice.waitFor();
   await search.press('ArrowDown');await page.keyboard.press('Enter');
   await popup.waitFor({state:'hidden'});assert(await branch.evaluate(node=>node===document.activeElement));
   await form.getByLabel('План тестов').selectOption('FUNCTIONAL');
   await close();await extended.getByRole('button',{name:'Запустить UI-тесты',exact:true}).click();
   assert.equal(await form.getByLabel('План тестов').inputValue(),'FUNCTIONAL');
   assert.match(await branch.innerText(),/develop/);
   await save('uiTests');await submit.dblclick();
   const queue=extended.locator('.ci-queue-confirmed');await queue.getByText('Прогон поставлен в очередь').waitFor();
   const calls=await page.evaluate(()=>window.ciHarness.calls.filter(call=>call.name==='run_remote_action'));
   assert.equal(calls.length,1);assert.deepEqual(calls[0].args.parameters,{branch:'develop',plan:'FUNCTIONAL'});
   assert.notEqual(calls[0].args.requestID,'server-run-0');
   await queue.getByRole('link',{name:'Открыть Jenkins'}).click();
   await page.waitForFunction(()=>window.ciHarness.links.at(-1)==='https://jenkins.example.invalid/queue/item/7/');
   await save('queue');
   await page.evaluate(()=>{window.ciHarness.state.runs[0].status='running';window.ciHarness.refresh();});
   await queue.waitFor({state:'hidden'});
   await page.evaluate(()=>window.ciHarness.submitStatus='unknown');
   await extended.getByRole('button',{name:'Запустить UI-тесты',exact:true}).click();
   await page.waitForFunction(()=>!document.querySelector('[data-action=ci-submit]').disabled);
   await submit.click();await form.getByText('Jenkins не подтвердил приём запроса.',{exact:false}).waitFor();
   assert.equal(await submit.isDisabled(),true);
   assert.equal(await queue.isVisible(),false);
   for(const width of [440,320]){
    await page.setViewportSize({width,height:950});
    const submitBounds=await submit.boundingBox();
    const closeBounds=await form.getByRole('button',{name:'Закрыть',exact:true}).boundingBox();
    assert(Math.abs(closeBounds.y-submitBounds.y)<1&&closeBounds.x>=submitBounds.x+submitBounds.width+6);
   }
   await save('launch-unconfirmed');
   await form.getByLabel('План тестов').selectOption('FUNCTIONAL');
   assert.equal(await submit.isEnabled(),true);
   await form.getByLabel('План тестов').selectOption('SMOKE');
   assert.equal(await submit.isDisabled(),true);
   const requests=await page.evaluate(()=>sessionStorage.getItem('fixtureCILaunches'));
   await page.reload();
   await extended.getByRole('button',{name:'Запустить UI-тесты',exact:true}).click();
   await form.getByText('Jenkins не подтвердил приём запроса.',{exact:false}).waitFor();
   assert.equal(await submit.isDisabled(),true);
   assert.equal(await page.evaluate(()=>sessionStorage.getItem('fixtureCILaunches')),requests);
   await form.getByLabel('План тестов').selectOption('FUNCTIONAL');
   assert.equal(await submit.isEnabled(),true);
   assert.deepEqual(errors,[]);
   console.log('PASS CI Extended '+host+' '+name+' at 100% (440 and 320 px)');
  }finally{await page.close();}
 }
}
