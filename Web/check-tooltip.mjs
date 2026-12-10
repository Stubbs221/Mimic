// Created by Василий Маслов on 15.11.2026.
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {mkdir, readFile} from 'node:fs/promises';
import {createRequire} from 'node:module';
import {build} from 'esbuild';

const require = createRequire(import.meta.url);
const {chromium} = require(process.env.MIMIC_PLAYWRIGHT_MODULE ?? 'playwright');
const profileTools=process.argv.includes('--profile-tools');
const reviewChecks=process.argv.includes('--review-checks');
const savedSteps=process.argv.includes('--saved-steps');
const macroCatalog=process.argv.includes('--macro-catalog');
const packaged = await readFile(new URL('../Sources/MimicMCP/Resources/panel.html', import.meta.url), 'utf8');
const codexHost = `
export class App {
 constructor() { window.tooltipFixtureApp = this; }
 async connect() {}
 getHostContext() { return null; }
 getHostCapabilities() { return {}; }
 async updateModelContext() {}
 async callServerTool({name, arguments: args}) {
  const fixture=window.profileToolReply(name,args); if(fixture!==undefined)return fixture;
  if (name === 'panel_macro_preview' && args.command.operation === 'alwaysOn') {
   const {macroID, alwaysOn} = args.command;
   const snapshot = window.tooltipFixtureState.macroPreview;
   const enabled = new Set(snapshot.alwaysOnMacroIDs);
   if (alwaysOn) enabled.add(macroID); else enabled.delete(macroID);
   snapshot.alwaysOnMacroIDs = [...enabled];
   return {content:[], _meta:{'mimic/private':snapshot}};
  }
  if (name === 'panel_macro_preview' && args.command.operation === 'openBuild') {
   window.tooltipFixtureOpenedBuild = args.command;
   return {content:[], _meta:{'mimic/private':window.tooltipFixtureState.macroPreview}};
  }
  if (name === 'panel_macro_preview' && args.command.operation === 'openDiagnosticsArtifact') {
   window.tooltipFixtureOpenedArtifact = args.command;
   return {content:[], _meta:{'mimic/private':window.tooltipFixtureState.macroPreview}};
  }
  if (name === 'panel_macro_preview' && args.command.operation === 'copyMacroReport') {
   window.tooltipFixtureCopiedReport = args.command;
   return {content:[], _meta:{'mimic/private':window.tooltipFixtureState.macroPreview}};
  }
  if (name === 'panel_macro_preview' && args.command.operation === 'reviewDiagnostics') {
   const {macroID, diagnosticsConfirmationID, reviewBase} = args.command;
   const snapshot = window.tooltipFixtureState.macroPreview;
   window.tooltipFixtureReviewedBase=reviewBase;
   snapshot.diagnosticsReview={id:diagnosticsConfirmationID,macroID,sha:'a'.repeat(40),baseSHA:'b'.repeat(40),ancestor:'c'.repeat(40)};
   return {content:[], _meta:{'mimic/private':snapshot}};
  }
  if (name === 'panel_macro_preview' && args.command.operation === 'launch') {
   window.tooltipFixtureLaunch = args.command;
   const snapshot = window.tooltipFixtureState.macroPreview;
   const entry = snapshot.entries.find(item => item.id === args.command.macroID);
   snapshot.run = {id:args.command.runID, macroID:entry.id, title:entry.title, phase:'working', nodes:entry.nodes, step:0};
   return {content:[], _meta:{'mimic/private':snapshot}};
  }
  if (name === 'panel_macro_preview' && args.command.operation === 'confirmPush') {
   window.tooltipFixturePushApproval = args.command;
   return {content:[], _meta:{'mimic/private':window.tooltipFixtureState.macroPreview}};
  }
  if (name === 'panel_macro_preview' && args.command.operation === 'resume') {
   const snapshot = window.tooltipFixtureState.macroPreview;
   if (args.command.runID !== snapshot.run.id) throw new Error('Wrong run to reconcile');
   if (snapshot.recoveryAction === 'checkPush') {
    snapshot.run.phase = 'push';
    snapshot.run.pushConfirmation = {id:'fresh-approval', oldSHA:'a'.repeat(40), newSHA:'b'.repeat(40), remoteChanged:true};
    snapshot.history[0].phase = 'push';
    snapshot.recoveryAction = undefined;
    return {content:[], _meta:{'mimic/private':snapshot}};
   }
   if (snapshot.recoveryAction === 'retryProfileAction' || snapshot.recoveryAction === 'retryAgentReview') {
    window.tooltipFixtureActionRetry = args.command;
    return {content:[], _meta:{'mimic/private':snapshot}};
   }
   if (snapshot.recoveryAction === 'restoreBuildResource') {
    window.tooltipFixtureRestore = args.command;
    const cause = 'В копии макроса установлена другая версия Nebula. Требуется версия 1.2.3.';
    Object.assign(snapshot.run.buildIssue, {short:'Сбой восстановления',cause,nextStep:'Устраните причину и повторите восстановление.'});
    snapshot.history[0].steps.at(-1).result = {...snapshot.run.stepResults[2],
     resourceRecoveries:[{name:'Nebula',message:cause}]};
    return {content:[], _meta:{'mimic/private':snapshot}};
   }
   if (snapshot.recoveryAction !== 'checkJenkins') throw new Error('Wrong action to reconcile');
   const jenkinsURL = 'https://jenkins.example.invalid/job/fixture/17/';
   snapshot.run.phase = 'accepted';
   snapshot.run.acceptedURL = jenkinsURL;
   snapshot.recoveryAction = undefined;
   const item = snapshot.history[0];
   item.phase = 'accepted';
   item.completedStages = item.totalStages;
   item.jenkinsURL = jenkinsURL;
   item.steps.at(-1).status = 'completed';
   item.steps.at(-1).result = {jenkinsURL};
   return {content:[], _meta:{'mimic/private':snapshot}};
  }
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
const serviceBlock='profile:fixture:test-preconditions';
const service = {
 id:'test-preconditions',block:serviceBlock,title:'Test Preconditions',actions:[{
  id:'subscription',title:'Выдать подписку',hint:'',usesUID:true,returnsUID:false,group:'Подписки',variants:[{
   id:'default',title:'По умолчанию',fields:[
    {id:'subscription_id',title:'ID подписки',kind:'integer',required:true,defaultValue:'6',advanced:false,secret:false},
    {id:'finish_time',title:'Дата окончания',kind:'datetime',required:false,defaultValue:'',advanced:false,secret:false},
    {id:'ps_key',title:'Источник продления',kind:'text',required:false,defaultValue:'',advanced:true,secret:false}
   ]
  }]
 }]
};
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

async function checkMacroCatalog(page,macro,id){
 await page.setViewportSize({width:720,height:640});
 await macro.getByRole('button',{name:'Добавить макрос',exact:true}).click();
 const catalog=macro.locator('dialog');
 const pick=key=>catalog.locator('[data-macro-catalog-item="'+key+'"]');
 const row=key=>pick(key).locator('..');
 const star=position=>catalog.locator('[data-macro-catalog-star="'+position+':active"]');
 const heading=catalog.locator('.macro-preview-catalog-detail h3');
 await row('ready').click({position:{x:3,y:3}});
 assert.equal(await heading.textContent(),'Проверить сборку');
 await pick('active').locator('.macro-preview-catalog-mark').click();
 assert.equal(await heading.textContent(),title);
 await pick('ready').press('Enter');
 assert.equal(await pick('ready').getAttribute('aria-pressed'),'true');
 const before=await star('row').boundingBox();
 await star('row').click();
 await catalog.getByRole('button',{name:'Снять звезду: '+title,exact:true}).waitFor();
 assert.deepEqual(await star('row').boundingBox(),before,id+' star changed size from 9 to 10');
 assert.equal(await heading.textContent(),'Проверить сборку');
 assert(await star('row').evaluate(element=>document.activeElement===element));

 await page.setViewportSize({width:320,height:640});
 await row('active').click({position:{x:3,y:3}});
 assert.equal(await heading.textContent(),title);
 const detailBefore=await star('detail').boundingBox();
 await star('detail').press('Enter');
 await catalog.getByRole('button',{name:'Поставить звезду: '+title,exact:true}).last().waitFor();
 const detailAfter=await star('detail').boundingBox();
 assert.deepEqual([detailBefore.width,detailBefore.height],[detailAfter.width,detailAfter.height]);
 assert.equal(await pick('active').getAttribute('aria-pressed'),'true');
 await catalog.screenshot({path:`${output}/${id}-macro-catalog.png`});
}

async function checkProfileTools(page,macro,id){
 const serviceTile=page.locator('[data-block="'+serviceBlock+'"]');
 const actions=serviceTile.getByRole('combobox',{name:'Действие',exact:true});
 const uid=serviceTile.getByRole('textbox',{name:'UID'});
 await page.setViewportSize({width:560,height:640});
 await uid.waitFor();
 await actions.selectOption('subscription');
 await page.waitForFunction(()=>document.querySelector('.service-namespace')?.textContent==='qa-demo');
 await uid.fill('482096');
 const run=serviceTile.getByRole('button',{name:'Выдать подписку',exact:true});
 const extra=serviceTile.getByRole('button',{name:'Дополнительно',exact:true});
 assert(await run.isEnabled());
 const geometry=await serviceTile.evaluate(tile=>{
  const shell=tile.getBoundingClientRect();
  const controls=[...tile.querySelectorAll('.service-tool input,.service-tool select,.service-tool button')]
   .filter(control=>control.getClientRects().length).map(control=>control.getBoundingClientRect());
  return {height:shell.height,fit:controls.every(control=>control.bottom<=shell.bottom+1&&control.right<=shell.right+1)};
 });
 assert(Math.abs(geometry.height-160)<1&&geometry.fit,JSON.stringify({id,geometry}));
 await serviceTile.screenshot({path:`${output}/${id}-service-mini.png`});
 await extra.press('Enter');
 const dialog=page.getByRole('dialog',{name:'Дополнительно',exact:true});
 assert.match(await dialog.innerText(),/Выдать подписку · UID 482096/);
 await page.keyboard.press('Escape');
 await dialog.waitFor({state:'hidden'});
 assert(await extra.evaluate(element=>document.activeElement===element));
 await run.click();
 await serviceTile.getByRole('button',{name:'Детали',exact:true}).click();
 const result=page.getByRole('dialog',{name:'Результат с секретными данными'});
 assert(!await result.innerText().then(text=>text.includes('fixture-token')));
 await result.screenshot({path:`${output}/${id}-service-secret-result.png`});
 await result.getByRole('checkbox').check();
 assert(await result.innerText().then(text=>text.includes('fixture-token')));
 await page.keyboard.press('Escape');
 await result.waitFor({state:'hidden'});
 await page.waitForFunction(block=>document.activeElement?.closest('[data-block]')?.dataset.block===block,serviceBlock);
 assert.equal(await page.evaluate(()=>window.profileToolCalls.length),1);

 await page.setViewportSize({width:320,height:560});
 const push=macro.getByRole('button',{name:'Подтвердить push',exact:true});
 await push.press('Enter');
 const popup=macro.locator('.macro-preview-popover:popover-open');
 const confirm=popup.getByRole('button',{name:'Подтвердить push',exact:true});
 await confirm.waitFor();
 try{await page.waitForFunction(()=>document.activeElement?.hasAttribute('data-macro-run-title'));}
 catch(error){
  const actual=await page.evaluate(()=>document.activeElement?.outerHTML?.slice(0,260));
  throw new Error(id+' did not focus the run review heading: '+actual,{cause:error});
 }
 assert.equal(await page.evaluate(()=>window.confirmedMacro),undefined);
 await page.keyboard.press('Tab');
 assert(await confirm.evaluate(element=>document.activeElement===element));
 assert.match(await popup.innerText(),/Удалённый SHA 123456.*[\s\S]*Локальный SHA abcdef/);
 await popup.screenshot({path:`${output}/${id}-macro-confirm.png`});
 await confirm.press('Enter');
 await popup.getByRole('link',{name:'Открыть запуск Jenkins'}).waitFor();
 const command=await page.evaluate(()=>window.confirmedMacro);
 assert.equal(command.confirmationID,'fixture-confirmation');
 assert.equal(command.runID,'run');
 assert.notEqual(command.oldSHA,command.newSHA);
 await page.keyboard.press('Escape');
 await popup.waitFor({state:'hidden'});
 const add=macro.getByRole('button',{name:'Добавить макрос',exact:true});
 await add.press('Enter');
 const catalog=macro.locator('dialog');
 const search=catalog.getByRole('textbox',{name:'Найти макрос'});
 await search.fill('Никаких совпадений');
 await catalog.getByText('Макросы не найдены').waitFor();
 await search.fill('Проверить');
 await catalog.getByRole('button',{name:'Проверить сборку',exact:true}).waitFor();
 await catalog.screenshot({path:`${output}/${id}-macro-catalog.png`});
}

let browser;
try {
 browser = await chromium.launch({headless: true, executablePath: process.env.MIMIC_CHROME_EXECUTABLE});
 const themes=[
  ['tileGrid','light','rgb(25, 27, 29)'],['tileGrid','dark','rgb(25, 27, 29)'],
  ['windows95','light','rgb(255, 255, 225)'],['windowsXP','light','rgb(255, 255, 225)']
 ];
 const matrix=reviewChecks||savedSteps?[['codex',...themes[0]]]:profileTools||macroCatalog?['codex','opencode'].flatMap(host=>themes.map(theme=>[host,...theme])):
  [...themes.map(theme=>['codex',...theme]),['opencode',...themes[1]]];
 for (const [host, appearance, scheme, expected] of matrix) {
  const page = await browser.newPage({viewport: {width: 282, height: 620}, colorScheme: scheme, reducedMotion: 'reduce'});
  page.setDefaultTimeout(5000);
  const errors = [];
  page.on('pageerror', error => errors.push(error.stack ?? error.message));
  await page.addInitScript(({host, appearance, state, profileTools, reviewChecks, savedSteps, macroCatalog, service}) => {
   state.codexAppearance = {version: 1, selection: appearance, revision: 1};
   window.tooltipFixtureState = state;
   window.profileToolReply=()=>undefined;
   if(macroCatalog){
    state.macroPreview.entries[0].stars=9;
    window.profileToolReply=(name,args)=>{
     if(name!=='panel_macro_preview'||args.command.operation!=='star')return;
     const snapshot=state.macroPreview;
     const item=snapshot.entries.find(entry=>entry.id===args.command.macroID);
     item.starred=args.command.starred;
     item.stars+=item.starred?1:-1;
     return {content:[],_meta:{'mimic/private':structuredClone(snapshot)}};
    };
   }
   if(savedSteps){
    const snapshot=state.macroPreview;
    snapshot.live=true;
    snapshot.run=undefined;
    const entry=snapshot.entries[0];
    entry.title='Сводка перед MR';
    entry.nodes=['buildForTesting','selectedTests','openSimulator','buildWarnings','swiftFormat','localizationCheck',
     'agentReview','waitJenkins','gitLabPipeline','mergeRequestSummary'].map(step=>({id:step,step,askAtLaunch:false,value:''}));
   }
   if(reviewChecks){
    const snapshot=state.macroPreview;
    const [review]=snapshot.entries;
    review.title='Проверка перед ревью';
    review.nodes=[{id:'check',step:'profileAction',actionID:'review-checks',askAtLaunch:false,value:''}];
    snapshot.live=true;
    snapshot.run=undefined;
    snapshot.diagnosticsActionIDs=['review-checks'];
    snapshot.reviewCheckActionIDs=['review-checks'];
    snapshot.agentReviewActionIDs=['review-checks'];
    snapshot.descriptions={[review.id]:'Проверяет форматирование Swift и ищет новые хардкоды. Затем Codex анализирует изменения. Отчёты сохраняются в истории.'};
   }
   if(profileTools){
    state.serviceTools=[service];
    state.layout.rows=[{id:'service-row',slots:[service.block,null]}];
    const context={checkout:state.context.checkoutId,namespace:'qa-demo',profileRevision:'fixture',sourceRevision:'fixture',appVersion:'456'};
    let form={uid:'482096',drafts:{},recent:[],result:null};
    window.profileToolCalls=[];
    window.profileToolReply=(name,args)=>{
     const reply=value=>({content:[],_meta:{'mimic/private':structuredClone(value)}});
     if(name==='panel_service_configuration')return reply({tool:service,context,state:form});
     if(name==='panel_service_save'){
      form={...form,uid:args.uid,drafts:args.drafts};return reply(form);
     }
     if(name==='panel_service_run'){
      window.profileToolCalls.push(args);
      form.result={phase:'success',requestID:args.requestID,actionID:args.actionID,variantID:args.variantID,
       uid:args.uid,namespace:context.namespace,subscriptionID:args.parameters.subscription_id??'6',data:{token:'fixture-token'}};
      return reply(form.result);
     }
     if(name==='panel_macro_preview'&&args.command.operation==='confirmPush'){
      window.confirmedMacro=args.command;
      state.macroPreview.run.phase='accepted';
      state.macroPreview.run.acceptedURL='https://jenkins.example.invalid/job/fixture/17/';
      return reply(state.macroPreview);
     }
    };
    const run=state.macroPreview.run;
    run.phase='push';
    run.pushConfirmation={id:'fixture-confirmation',oldSHA:'1234567890abcdef1234567890abcdef12345678',newSHA:'abcdef1234567890abcdef1234567890abcdef12'};
   }
   if (host === 'opencode') {
    window.mimicOpenCode = {
     async call(name,args) {
      const fixture=window.profileToolReply(name,args); if(fixture!==undefined)return fixture;
      return name.startsWith('panel_') ? {content: [], _meta: {'mimic/private': {}}} :
       {content: [], structuredContent: window.tooltipFixtureState};
     },
     onVisibility(callback) { window.tooltipFixtureVisibility = callback; callback(true); },
     async openLink() {}, async sendMessage() { return 'sent'; }
    };
   }
  }, {host, appearance, state, profileTools, reviewChecks, savedSteps, macroCatalog, service});
  await page.goto(`${base}/${host}`);
  const macro = page.locator('.macro-preview:visible').first();
  if(macroCatalog){
   await checkMacroCatalog(page,macro,`${host}-${appearance}-${scheme}`);
   assert.deepEqual(errors, []);
   await page.close();
   continue;
  }
  if(savedSteps){
   const pin=macro.locator('[data-macro-focus=active]');
   await pin.click();
   await page.waitForFunction(()=>window.tooltipFixtureLaunch?.macroID==='active');
   assert.equal(await page.evaluate(()=>window.tooltipFixtureLaunch.answers),undefined);
   const run=macro.locator('.macro-preview-popover:popover-open');
   await pin.click();
   await run.getByText(/Собрать тестовые таргеты/).first().waitFor();
   await page.evaluate(()=>{
    const state=window.tooltipFixtureState,snapshot=state.macroPreview,run=snapshot.run;
    run.phase='completed';run.step=run.nodes.length-1;
    snapshot.history=[{id:run.id,macroID:run.macroID,step:'mergeRequestSummary',phase:'completed',
     completedStages:run.nodes.length,totalStages:run.nodes.length,steps:run.nodes.map(node=>({step:node.step,status:'completed'}))}];
    const steps=snapshot.history[0].steps;
    steps[8].result={extended:[{id:'pipeline',url:'https://gitlab.example.invalid/project/-/pipelines/7'}]};
    steps[9].result={extended:[{id:'report'}],profileActions:[{id:'report',message:'Отчёт готов',diagnosticsArtifacts:['report']}]};
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   await run.getByRole('button',{name:'История запусков'}).click();
   await run.getByRole('button',{name:/Выполнено · Подготовить сводку для MR · 10 из 10/}).click();
   const details=run.locator('.macro-preview-history-details');
   await details.getByRole('button',{name:'Скопировать сводку'}).click();
   await page.waitForFunction(()=>window.tooltipFixtureCopiedReport?.profileActionAttemptID==='report');
   assert.equal(await details.getByRole('link',{name:'Открыть результат CI'}).getAttribute('href'),
    'https://gitlab.example.invalid/project/-/pipelines/7');
   const geometry=await details.boundingBox();
   assert(geometry.x>=0&&geometry.x+geometry.width<=282);
   await page.screenshot({path:`${output}/codex-saved-steps.png`});
   assert.deepEqual(errors,[]);
   await page.close();
   continue;
  }
  if(reviewChecks){
   await macro.getByRole('button',{name:'Добавить макрос',exact:true}).click();
   const catalog=macro.locator('dialog');
   await catalog.getByRole('button',{name:'Проверка перед ревью',exact:true}).click();
   const description=catalog.getByText(/Затем Codex анализирует изменения/);
   await description.waitFor();
   const bounds=await description.boundingBox();
   assert(bounds.x>=0&&bounds.x+bounds.width<=282);
   await page.keyboard.press('Escape');
   await catalog.waitFor({state:'hidden'});
   await macro.locator('[data-macro-focus=active]').click();
   const baseInput=macro.getByRole('textbox',{name:'База сравнения'});
   const launch=macro.getByRole('button',{name:'Запустить макрос'});
   await macro.getByText(/Codex получит Swift diff/).waitFor();
   await page.waitForFunction(() => window.tooltipFixtureReviewedBase==='origin/develop');
   assert.equal(await baseInput.inputValue(),'origin/develop');
   await macro.getByText(/Общий предок/).waitFor();
   assert(await launch.isEnabled());
   await baseInput.fill('origin/release/fixture');
   assert(await launch.isDisabled());
   await macro.getByRole('button',{name:'Сверить базу',exact:true}).click();
   await page.waitForFunction(() => window.tooltipFixtureReviewedBase==='origin/release/fixture');
   await macro.getByText(/Общий предок/).waitFor();
   await launch.click();
   await page.waitForFunction(() => window.tooltipFixtureLaunch?.diagnosticsConfirmationID===window.tooltipFixtureState.macroPreview.diagnosticsReview.id);
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    const snapshot = state.macroPreview;
    const attempt = {id:'review-attempt', message:'Локальные проверки готовы. Лимит Codex исчерпан.',
     reviewOutcome:'clean', agentReviewFailed:true, diagnosticsArtifacts:['report','patch']};
    snapshot.run.phase = 'interrupted';
    snapshot.run.stepResults = {0:{profileActions:[attempt]}};
    snapshot.recoveryAction = 'retryAgentReview';
    snapshot.profileActionAttemptID = attempt.id;
    snapshot.history = [{id:snapshot.run.id,macroID:snapshot.run.macroID,phase:'interrupted',
     step:'profileAction',completedStages:0,totalStages:1,steps:[{step:'profileAction',status:'failed',result:{profileActions:[attempt]}}]}];
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   const recovery=macro.getByRole('button',{name:'Повторить ИИ-ревью',exact:true});
   await recovery.first().click();
   await page.waitForFunction(() => window.tooltipFixtureActionRetry?.profileActionAttemptID === 'review-attempt');
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    const snapshot = state.macroPreview;
    const attempt = snapshot.history[0].steps[0].result.profileActions[0];
    attempt.agentReviewFailed = false;
    attempt.message = 'ИИ-ревью готово';
    attempt.diagnosticsArtifacts.push('agentReview');
    snapshot.history[0].phase = 'completed';
    snapshot.history[0].completedStages = 1;
    snapshot.run.phase = 'completed';
    snapshot.recoveryAction = undefined;
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   await macro.getByRole('button',{name:'История запусков',exact:true}).click();
   const attemptRow = macro.getByRole('button',{name:'ИИ-ревью готово · 1 из 1',exact:true});
   if (await attemptRow.getAttribute('aria-expanded') !== 'true') await attemptRow.click();
   await macro.locator('.macro-preview-history-details').getByRole('button',{name:'Открыть ИИ-ревью',exact:true}).click();
   await page.waitForFunction(() => window.tooltipFixtureOpenedArtifact?.diagnosticsArtifact === 'agentReview');
   assert.deepEqual(errors,[]);
   await page.close();
   continue;
  }
  if(profileTools){
   await checkProfileTools(page,macro,`${host}-${appearance}-${scheme}`);
   assert.deepEqual(errors,[]);
   await page.close();
   continue;
  }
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
   const snapshot = window.tooltipFixtureState.macroPreview;
   snapshot.run.phase = 'push';
   snapshot.checkoutBlocker = 'Checkout занят макросом «' + snapshot.run.title + '». Подтвердить push.';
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
  assert.equal(await run.locator('.macro-preview-stage').count(), 0);
  assert.equal(await macro.locator('.macro-preview-stages .macro-preview-stage').count(), nodes.length);
  assert.equal(await macro.locator('.macro-preview-stages [data-state=paused]').count(), 1);
  const runFooter=run.locator('.macro-preview-run-footer');
  assert.deepEqual(await runFooter.locator('button').allTextContents(),['История','Отменить']);
  assert.equal(await run.locator('.macro-preview-run-heading').getByRole('button',{name:'Закрыть',exact:true}).count(),1);
  assert.equal(await runFooter.getByRole('button',{name:'Закрыть',exact:true}).count(),0);
  const navigation=runFooter.locator('.macro-preview-run-secondary button');
  const [historyButton,cancelButton]=await Promise.all([navigation.first().boundingBox(),navigation.last().boundingBox()]);
  assert.equal(historyButton.y,cancelButton.y,'History and cancellation stay on the same line at narrow width');
  assert.equal(await run.locator('.macro-preview-history').count(), 0);
  const alwaysOn = run.getByRole('switch', {name: 'Всегда сверху'});
  assert.equal(await alwaysOn.count(), 0);
  const popupBox = await run.boundingBox(), titleBox = await run.locator('h3').boundingBox();
  assert(titleBox.x - popupBox.x <= 14, 'run title uses the popover inset');
  assert(popupBox.x >= 0 && popupBox.x + popupBox.width <= 282, 'run actions fit the narrow viewport');
  if (host === 'codex') {
   await page.evaluate(() => {
    const state=window.tooltipFixtureState,snapshot=state.macroPreview;
    window.fixtureMacroPush=snapshot.run;
    snapshot.run={...snapshot.run,phase:'interrupted',pushConfirmation:undefined};
    snapshot.recoveryAction='checkPush';
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   const reconcile=runFooter.getByRole('button',{name:'Сверить SHA',exact:true});
   await reconcile.waitFor();
   await page.setViewportSize({width:420,height:620});
   await page.waitForFunction(()=>document.querySelector('.macro-preview-popover:popover-open')?.getBoundingClientRect().width===340);
   const regular=await Promise.all([reconcile.boundingBox(),navigation.first().boundingBox(),navigation.last().boundingBox()]);
   assert(regular.every(box=>Math.abs(box.y-regular[0].y)<=1),'Recovery, history and cancellation share one row at 340 px');
   assert.deepEqual(await run.evaluate(node=>Array.from(node.children,child=>child.className)),
    ['macro-preview-run-heading','macro-preview-run-status','macro-preview-run-footer']);
   await run.screenshot({path:`${output}/${host}-${appearance}-${scheme}-macro-recovery.png`});
   await page.setViewportSize({width:235,height:620});
   const narrow=await Promise.all([reconcile.boundingBox(),navigation.first().boundingBox(),navigation.last().boundingBox()]);
   assert(narrow[0].y+narrow[0].height<=narrow[1].y&&narrow[1].y===narrow[2].y,'Narrow recovery keeps history and cancellation together below the main action');
   await run.screenshot({path:`${output}/${host}-${appearance}-${scheme}-macro-recovery-narrow.png`});
   await page.setViewportSize({width:282,height:620});
   await page.evaluate(() => {
    const state=window.tooltipFixtureState;
    state.macroPreview.run=window.fixtureMacroPush;
    state.macroPreview.recoveryAction=undefined;
    delete window.fixtureMacroPush;
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   await page.keyboard.press('Escape');
   await run.waitFor({state: 'hidden'});
   await page.waitForFunction(() => document.activeElement?.dataset.macroFocus === 'active');
   await ready.click();
   assert.equal(await alwaysOn.isChecked(), false, 'another macro keeps its own setting');
   await alwaysOn.focus();
   await page.keyboard.press('Space');
   await page.waitForFunction(() => window.tooltipFixtureState.macroPreview.alwaysOnMacroIDs?.includes('ready'));
   assert(await alwaysOn.isChecked());
   assert(await alwaysOn.evaluate(control => document.activeElement === control));
   await page.screenshot({path: `${output}/${host}-${appearance}-${scheme}-always-on.png`});
   const launch = run.getByRole('button', {name:'Запустить макрос'});
   const blocker = run.locator('[data-macro-checkout-blocker]:visible');
   assert(await launch.isDisabled());
   assert.equal(await blocker.innerText(), 'Checkout занят макросом «' + title + '». Подтвердить push.');
   const blockerBox = await blocker.boundingBox();
   const reviewBox = await run.boundingBox();
   assert(blockerBox.x >= 0 && blockerBox.x + blockerBox.width <= 282);
   assert(blockerBox.y >= reviewBox.y && blockerBox.y + blockerBox.height <= reviewBox.y + reviewBox.height);
   await page.screenshot({path: `${output}/${host}-${appearance}-${scheme}-macro-blocker.png`});
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    state.macroPreview.run.phase = 'completed';
    state.macroPreview.checkoutBlocker = undefined;
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   await blocker.waitFor({state:'hidden'});
   assert(await launch.isEnabled());
   await page.keyboard.press('Escape');
   await run.waitFor({state: 'hidden'});
   await page.waitForFunction(() => document.activeElement?.dataset.macroFocus === 'ready');
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    state.macroPreview.run.phase = 'push';
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   await active.click();
   await run.waitFor();
   assert.equal(await alwaysOn.count(), 0);
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    const snapshot = state.macroPreview;
    snapshot.run.nodes.push({id:'jenkins', step:'jenkins', value:'SMOKE', askAtLaunch:false});
    snapshot.run.step = 2;
    snapshot.run.phase = 'interrupted';
    snapshot.recoveryAction = 'checkJenkins';
    snapshot.history = [{id:snapshot.run.id, macroID:snapshot.run.macroID, revision:1, branch:'feature/very-long-branch-required-by-a-checkout-fixture',
     phase:'interrupted', step:'jenkins', completedStages:2, totalStages:3,
     steps:[{step:'rebase', status:'completed', result:{sha:'0123456789abcdef0123456789abcdef01234567'}},
      {step:'bootstrap', status:'completed'}, {step:'jenkins', status:'unknown'}]}];
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   await run.getByRole('button', {name:'История запусков'}).click();
   assert.equal(await run.locator('.macro-preview-run-progress').count(), 0);
   const history = run.locator('.macro-preview-history');
   const row = history.getByRole('button', {name:'Прервано · АТ в Jenkins · 2 из 3'});
   await row.focus();
   await page.keyboard.press('Enter');
   assert.equal(await row.getAttribute('aria-expanded'), 'true');
   const details = history.locator('.macro-preview-history-details');
   assert.match(await details.innerText(), /Rebase · Выполнено[\s\S]*Bootstrap · Выполнено[\s\S]*АТ в Jenkins · Исход неизвестен/);
   assert.equal(await details.getByRole('link').count(), 0);
   await details.getByRole('button', {name:'Проверить запрос Jenkins'}).click();
   const ci = details.getByRole('link', {name:'Открыть запуск Jenkins'});
   assert.equal(await ci.getAttribute('href'), 'https://jenkins.example.invalid/job/fixture/17/');
   const detailsBox = await details.boundingBox();
   assert(detailsBox.x >= 0 && detailsBox.x + detailsBox.width <= 282);
   await page.screenshot({path: `${output}/${host}-${appearance}-${scheme}-macro-history.png`});
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    const snapshot = state.macroPreview;
    snapshot.run.nodes[2] = {id:'build', step:'buildIOS', value:'iOS Simulator', askAtLaunch:false};
    snapshot.run.phase = 'interrupted';
    snapshot.run.acceptedURL = undefined;
    snapshot.recoveryAction = 'retryBuild';
    Object.assign(snapshot.history[0], {phase:'interrupted', step:'buildIOS', jenkinsURL:undefined, completedStages:2});
    const nebula = {outcome:'notStarted',short:'Нет Nebula',cause:'В копии макроса нет обязательных ресурсов: Nebula.',
     nextStep:'Восстановите ресурсы в копии макроса. Mimic сверит их и повторит сборку.',resourceName:'Nebula'};
    const compiler = {outcome:'failed',short:'Ошибка Xcode',cause:'Xcode вернул код выхода 7.',
     nextStep:'Откройте сборку в Mimic и проверьте вывод Xcode.'};
    const builds = [{id:'fixture-nebula',status:'failed',issue:nebula},{id:'fixture-build',status:'failed',exitCode:7,issue:compiler}];
    snapshot.run.buildIssue = compiler;
    snapshot.run.stepResults = {2:{builds}};
    snapshot.history[0].steps[2] = {step:'buildIOS', status:'failed', result:{builds}};
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   assert.match(await details.innerText(), /Сборка не началась[\s\S]*Nebula[\s\S]*Сборка завершилась с ошибкой · код выхода 7/);
   assert(await details.getByRole('button', {name:'Повторить сборку'}).isEnabled());
   await details.getByRole('button', {name:'Открыть сборку в Mimic'}).click();
   await page.waitForFunction(() => window.tooltipFixtureOpenedBuild?.buildID === 'fixture-build' &&
    window.tooltipFixtureOpenedBuild?.runID === window.tooltipFixtureState.macroPreview.run.id);
   await page.keyboard.press('Escape');
   await run.waitFor({state:'hidden'});
   const currentAction = macro.locator('[data-macro-focus=running]');
   assert.equal(await currentAction.getAttribute('aria-label'), 'Ошибка Xcode');
   await currentAction.click();
   await run.getByText('Xcode вернул код выхода 7.').waitFor();
   assert(await run.getByText('Откройте сборку в Mimic и проверьте вывод Xcode.').isVisible());
   assert(await run.getByRole('button',{name:'Открыть сборку в Mimic'}).isVisible());
   await page.screenshot({path:`${output}/${host}-${appearance}-${scheme}-macro-xcode-error.png`});
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    const run = state.macroPreview.run;
    run.stepResults[2].builds.pop();
    run.buildIssue = {...run.stepResults[2].builds[0].issue};
    state.macroPreview.recoveryAction = 'restoreBuildResource';
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   await run.getByText('В копии макроса нет обязательных ресурсов: Nebula.').waitFor();
   assert.equal(await currentAction.getAttribute('aria-label'), 'Нет Nebula');
   assert(await run.getByText('Восстановите ресурсы в копии макроса. Mimic сверит их и повторит сборку.').isVisible());
   assert.equal(await run.getByRole('button',{name:'Открыть сборку в Mimic'}).count(), 0);
   await page.screenshot({path:`${output}/${host}-${appearance}-${scheme}-macro-nebula.png`});
   await run.getByRole('button',{name:'Восстановить Nebula'}).click();
   await page.waitForFunction(() => window.tooltipFixtureRestore?.runID === window.tooltipFixtureState.macroPreview.run.id);
   const versionError = 'В копии макроса установлена другая версия Nebula. Требуется версия 1.2.3.';
   await run.getByText(versionError).waitFor();
   assert.equal(await currentAction.getAttribute('aria-label'), 'Сбой восстановления');
   await run.getByRole('button',{name:'История запусков'}).click();
   const buildRow = history.getByRole('button',{name:'Прервано · Собрать iOS · 2 из 3'});
   if (await buildRow.getAttribute('aria-expanded') !== 'true') await buildRow.click();
   await details.getByText('Восстановление Nebula',{exact:true}).waitFor();
   assert(await details.getByText(versionError,{exact:true}).isVisible());
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    const snapshot = state.macroPreview;
    const actionTitle = 'Подготовить фикстуру';
    const message = 'Действие завершилось с кодом 9.';
    snapshot.run.nodes[2] = {id:'fixture-action',step:'profileAction',actionTitle,value:'',askAtLaunch:false};
    snapshot.run.buildIssue = undefined;
    snapshot.run.failure = message;
    snapshot.recoveryAction = 'retryProfileAction';
    snapshot.profileActionAttemptID = 'failed-fixture-attempt';
    snapshot.history[0].step = 'profileAction';
    snapshot.history[0].steps[2] = {step:'profileAction',actionTitle,status:'failed',result:{profileActions:[{message}]}};
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   const actionRow = history.getByRole('button',{name:'Прервано · Подготовить фикстуру · 2 из 3'});
   if (await actionRow.getAttribute('aria-expanded') !== 'true') await actionRow.click();
   await details.getByText('Действие завершилось с кодом 9.',{exact:true}).waitFor();
   await details.getByRole('button',{name:'Повторить действие',exact:true}).click();
   await page.waitForFunction(() => window.tooltipFixtureActionRetry?.profileActionAttemptID === 'failed-fixture-attempt');
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    const snapshot = state.macroPreview;
    snapshot.run.nodes[2] = {id:'push',step:'push',value:'',askAtLaunch:false};
    snapshot.run.failure = undefined;
    snapshot.recoveryAction = 'checkPush';
    snapshot.history[0].step = 'push';
    snapshot.history[0].steps[2] = {step:'push',status:'unknown'};
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   const checkSHA = details.getByRole('button',{name:'Сверить SHA',exact:true});
   await checkSHA.focus();
   await page.keyboard.press('Enter');
   const pushRow = history.getByRole('button',{name:'Ожидает подтверждения · Push · 2 из 3'});
   await page.waitForFunction(() => document.activeElement?.textContent === 'Ожидает подтверждения · Push · 2 из 3');
   await page.keyboard.press('Enter');
   assert.equal(await pushRow.getAttribute('aria-expanded'),'false');
   assert.equal(await page.evaluate(() => window.tooltipFixturePushApproval),undefined);
   await pushRow.click();
   const freshApproval = details.getByRole('button',{name:'Подтвердить push',exact:true});
   await freshApproval.focus();
   await page.keyboard.press('Enter');
   await page.waitForFunction(() => window.tooltipFixturePushApproval?.confirmationID === 'fresh-approval');
   await page.keyboard.press('Escape');
   await run.waitFor({state:'hidden'});
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    state.macroPreview.live = true;
    state.macroPreview.run = undefined;
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   await ready.click();
   await page.waitForFunction(() => window.tooltipFixtureLaunch?.macroID === 'ready');
   assert.equal(await run.count(), 0, 'a live macro with fixed inputs starts directly from its pin');

   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    const snapshot = state.macroPreview;
    state.macroPreview = undefined;
    state.macroPilot = {profileID:'fixture',checkout:state.context.checkoutId,branch:state.context.branch,snapshot};
    state.layout = {version:1,revision:2,rows:[{id:crypto.randomUUID(),slots:['bootstrap']},{id:crypto.randomUUID(),slots:['macros']}]};
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   const inGrid = page.locator('[data-block=macros] .macro-preview');
   await inGrid.getByRole('button',{name:'Управлять: Проверить сборку'}).waitFor();
   const preview = page.locator('.macro-preview[hidden]');
   assert.equal(await preview.count(), 1);
   assert.equal(await preview.boundingBox(), null, 'the inactive demo launcher leaves no gap above the grid');
   assert.equal(await page.locator('.macro-preview:visible').count(), 1);
   assert.equal((await page.locator('[data-block=macros]').boundingBox()).height, 160);
   await page.screenshot({path:`${output}/${host}-${appearance}-${scheme}-macro-placement.png`});
   await page.evaluate(() => {
    const state = window.tooltipFixtureState;
    state.context.profileID = 'other-profile';
    const snapshot = state.macroPilot.snapshot;
    snapshot.recoveryOnly = true;
    snapshot.entries = snapshot.entries.filter(entry => entry.id === snapshot.run.macroID);
    snapshot.pins.ids = [snapshot.run.macroID];
    snapshot.run.phase = 'interrupted';
    snapshot.run.stopsAfterReconciliation = true;
    snapshot.recoveryAction = 'checkPush';
    window.tooltipFixtureApp.ontoolresult({structuredContent:state});
   });
   await inGrid.getByRole('button',{name:'Сверить отправку',exact:true}).click();
   await inGrid.getByRole('button',{name:'Сверить SHA',exact:true}).waitFor();
   assert.equal(await inGrid.getByRole('button',{name:'Добавить макрос',exact:true}).count(),0);
   assert.equal(await inGrid.getByRole('button',{name:'Отменить макрос',exact:true}).count(),0);
  }
  assert.deepEqual(errors, []);
  await page.close();
 }
 console.log(macroCatalog?'PASS: macro catalog row hit targets, independent star, keyboard focus and stable 9 ↔ 10 geometry in Codex and OpenCode':reviewChecks?'PASS: Codex fixture, default review base, editing invalidates confirmation and new base can be confirmed':profileTools
  ?'PASS: Codex and OpenCode in four themes, direct profile action, secure result, narrow push review and macro catalog'
  :'PASS: Codex and OpenCode fixture hosts, four skins, narrow wrapping, warm hover, Tab/Escape, unavailable pins, macro stage and per-macro Always-on control');
} finally {
 await browser?.close();
 await new Promise(resolve => server.close(resolve));
}
