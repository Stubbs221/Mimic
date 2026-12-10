//
//  check-settings-panel.mjs
//  Mimic Web
//
//  Created by Василий Маслов on 16.11.2026.
import assert from 'node:assert/strict';
import {mkdir,readFile} from 'node:fs/promises';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';
import {build} from 'esbuild';

const require=createRequire(import.meta.url);
const {chromium}=require(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const menusOnly=process.argv.includes('--menus-only'),noticesOnly=process.argv.includes('--notices-only'),usageOnly=process.argv.includes('--usage-only');
const catalogOnly=process.argv.includes('--catalog-only');
const cleanupOnly=process.argv.includes('--cleanup-only');
const output=process.env.MIMIC_SETTINGS_OUTPUT??(catalogOnly?'/private/tmp/mimic-k1-web':usageOnly?'/private/tmp/mimic-ai-usage-web':cleanupOnly?'/private/tmp/mimic-cleanup-hosts':noticesOnly?'/private/tmp/mimic-notices-web':menusOnly?'/private/tmp/mimic-menus-web':'/private/tmp/mimic-settings-web');
await mkdir(output,{recursive:true});
const html=await buildHostFixture(await readFile('../Sources/MimicMCP/Resources/panel.html','utf8'));
const server=createServer((_,response)=>{
 response.setHeader('Content-Type','text/html;charset=utf-8');
 response.end(html);
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});
try{
 const themes=[['b-light','tileGrid','light'],['b-dark','tileGrid','dark'],['win95','windows95','light'],['xp','windowsXP','light']];
 for(const host of ['codex','opencode'])for(const [theme,appearance,colorScheme] of themes)for(const width of catalogOnly?[488,292]:[360]){
  const page=await browser.newPage({viewport:{width,height:catalogOnly?470:520},deviceScaleFactor:1,colorScheme,reducedMotion:'reduce'});
  page.setDefaultTimeout(6500);
  const errors=[];
  page.on('pageerror',error=>errors.push(error.message));
  const id=host+'-'+theme;
  try{
   await page.addInitScript(installFixture,{host,appearance,usageOnly,cleanupOnly});
   await page.goto(`http://127.0.0.1:${server.address().port}/`);
   const gear=page.getByRole('button',{name:'Настройки',exact:true});
   const popup=page.locator('.chrome-popover');
   const action=operation=>popup.locator('[data-setup="'+operation+'"]');
   const message=popup.locator('.chrome-setup-message');
   const themeMessage=popup.locator('.appearance-message');
   const patch=value=>page.evaluate(value=>window.changeSettingsFixture(value),value);
   if(catalogOnly){
    await verifyPlacementCatalog(page,patch,id,appearance,width);
    assert.deepEqual(errors,[]);
    console.log(`PASS K1 ${id} ${width} at 100% ready focus hover pressed no-results all-added revision-conflict`);
    continue;
   }
   if(usageOnly){
    await verifyUsage(page,patch,id);
    assert.deepEqual(errors,[]);
    console.log('PASS',id,'AI limits at 100% Mini/Full/Extended ready focus hover pressed loading empty error; Extended disabled; compact refresh absent');
    continue;
   }
   if(cleanupOnly){
    await verifyCleanup(page,patch,id);
    assert.deepEqual(errors,[]);
    console.log('PASS',id,'Cleanup Mini at 100% ready focus hover pressed disabled loading empty error');
    continue;
   }
   if(menusOnly||noticesOnly){
    if(noticesOnly)await verifyNotices(page,patch,id,host);
    else await verifyPanelMenu(page,popup,patch,id);
    assert.deepEqual(errors,[]);
    console.log('PASS',id);
    continue;
   }
   await gear.press('Enter');
   assert.equal(await popup.locator('[data-setup]').count(),6);
   assert.equal(await action('profile').evaluate(n=>n===document.activeElement),true);
   const about=popup.locator('.mimic-about');
   assert.match(await about.innerText(),/1\.99.*410/s);
   await about.screenshot({path:`${output}/${id}-native-version.png`});
   await patch({delivery:{native:{version:'1.99.0'},helper:{version:'0.9.0',build:'111'}}});
   await about.getByText('Mimic 1.99.0 · Сборка —',{exact:true}).waitFor();
   await about.screenshot({path:`${output}/${id}-missing-build.png`});
   await patch({delivery:{native:{version:'   ',build:'410'},helper:{version:'0.9.0',build:'111'}}});
   await about.getByText('Версия недоступна',{exact:true}).waitFor();
   await about.screenshot({path:`${output}/${id}-missing-version.png`});
   await patch({delivery:{native:{version:'1.99.0',build:'410'}}});
   await popup.screenshot({path:`${output}/${id}-ready.png`});
   await page.keyboard.press('ArrowDown');
   assert.equal(await action('xcode').evaluate(n=>n===document.activeElement),true);
   await page.keyboard.press('Escape');
   assert.equal(await popup.isHidden(),true);
   assert.equal(await gear.evaluate(n=>n===document.activeElement),true);

   await page.setViewportSize({width:360,height:430});
   await patch({checkout:false});
   await gear.click();
   for(const operation of ['xcode','target','credentials'])assert.equal(await action(operation).isDisabled(),true);
   for(const operation of ['profile','notifications','appearance'])assert.equal(await action(operation).isEnabled(),true);
   await popup.screenshot({path:`${output}/${id}-unbound.png`});
   await action('profile').click();
   await message.filter({hasText:'Открываем настройки в Mimic'}).waitFor();
   await page.waitForFunction(()=>window.settingsCalls.some(([name,args])=>name==='panel_setup'&&args.operation==='profile'));
   for(const operation of ['profile','xcode','target','credentials','notifications'])assert.equal(await action(operation).isDisabled(),true);
   assert.equal(await action('appearance').isEnabled(),true);
   await patch({profileImport:{importing:true,failed:false}});
   await page.evaluate(()=>window.releaseSettingsSetup());
   await message.filter({hasText:'Импортируем профиль…'}).waitFor();
   assert.equal(await action('profile').isDisabled(),true);
   await patch({profileImport:{importing:false,failed:true}});
   await message.filter({hasText:'Проверьте файл .mimicprofile'}).waitFor();
   await assertFeedbackFits(popup,message);
   await popup.screenshot({path:`${output}/${id}-import-error.png`});
   assert.equal(await action('profile').isEnabled(),true);
   await patch({checkout:true,profileImport:{importing:false,failed:false}});
   assert.equal(await action('credentials').isEnabled(),true);
   assert.equal(await action('notifications').isEnabled(),true);

   await action('appearance').press('Enter');
   assert.equal(await popup.getAttribute('data-popup'),'appearance');
   assert.equal(await popup.getByRole('radio').count(),3);
   const selected=popup.locator('[aria-checked=true]');
   assert.equal(await selected.getAttribute('data-appearance-choice'),appearance);
   assert.equal(await selected.evaluate(n=>n===document.activeElement),true);
   const other=popup.locator('[data-appearance-choice="'+(appearance==='windows95'?'tileGrid':'windows95')+'"]');
   await popup.screenshot({path:`${output}/${id}-appearance.png`});
   await other.click();
   await themeMessage.filter({hasText:'Сохранение…'}).waitFor();
   await page.waitForFunction(()=>!!window.releaseSettingsAppearance);
   assert.equal(await popup.locator('[role=radiogroup]').getAttribute('aria-busy'),'true');
   await page.evaluate(()=>window.releaseSettingsAppearance(false));
   await themeMessage.filter({hasText:'Не удалось сохранить оформление'}).waitFor();
   await assertFeedbackFits(popup,themeMessage);
   const clippedChoice=await popup.locator('.appearance-choice').evaluateAll(cards=>cards.some(card=>{
    const title=card.querySelector('.appearance-choice-title').getBoundingClientRect();
    return title.bottom>card.getBoundingClientRect().bottom;
   }));
   assert.equal(clippedChoice,false,'The scroll container preserves the height of every preview');
   assert.equal(await selected.getAttribute('data-appearance-choice'),appearance);
   assert.equal(await other.evaluate(n=>n===document.activeElement),true);
   await popup.screenshot({path:`${output}/${id}-save-error.png`});

   await other.press('Enter');
   await page.waitForFunction(()=>!!window.releaseSettingsAppearance);
   await page.evaluate(()=>window.releaseSettingsAppearance(true));
   await page.waitForFunction(appearance=>document.documentElement.dataset.appearance!==appearance,appearance);
   assert.equal(await popup.isVisible(),true);
   assert.equal(await selected.getAttribute('data-appearance-choice'),await other.getAttribute('data-appearance-choice'));
   assert.equal(await other.evaluate(n=>n===document.activeElement),true);
   assert.equal(await themeMessage.isHidden(),true);
   await page.keyboard.press('Escape');
   assert.equal(await popup.isHidden(),true);
   assert.equal(await gear.evaluate(n=>n===document.activeElement),true);

   await gear.click();
   await page.setViewportSize({width:288,height:320});
   await page.waitForFunction(()=>document.querySelector('.chrome-popover').getBoundingClientRect().bottom<=innerHeight);
   const geometry=await popup.evaluate(node=>{
    const box=node.getBoundingClientRect(),body=node.querySelector('.chrome-popover-body');
    return {width:innerWidth,height:innerHeight,left:box.left,right:box.right,bottom:box.bottom,scroll:body.scrollHeight,client:body.clientHeight};
   });
   assert(geometry.left>=0&&geometry.right<=geometry.width&&geometry.bottom<=geometry.height,JSON.stringify({id,geometry}));
   assert(geometry.scroll>geometry.client,'The body remains scrollable in a short viewport');

   await page.keyboard.press('Escape');
   await page.setViewportSize({width:360,height:520});
   await patch({toolsUnavailable:true});
   const setupEntry=page.locator('[data-block=utils]').getByRole('button',{name:'Настройки окружения',exact:true});
   await setupEntry.press('Enter');
   assert.equal(await action('profile').isVisible(),true);
   assert.equal(await setupEntry.getAttribute('aria-expanded'),'true');
   await page.keyboard.press('Escape');
   assert.equal(await setupEntry.evaluate(n=>n===document.activeElement),true);
   assert.deepEqual(errors,[]);
   console.log('PASS',id);
  }finally{await page.close();}
 }
 console.log('PASS: '+(catalogOnly?'K1 tile placement':usageOnly?'AI limits, trend and pace':cleanupOnly?'Cleanup Mini':noticesOnly?'task notices, errors, confirmation and update admission':menusOnly?'panel menu and project context':'setup, profile import and appearance')+' via both hosts in four themes at 100%');
}finally{await browser.close();server.close();}

// Keep the production menu and layout editor in the keyboard path for both hosts.
async function verifyPanelMenu(page,popup,patch,id){
 const menu=page.getByRole('button',{name:'Меню панели',exact:true});
 const close=popup.getByRole('button',{name:'Закрыть',exact:true});
 const action=label=>popup.getByRole('button',{name:label,exact:true});
 const refresh=action('Обновить'),context=action('Контекст проекта'),edit=action('Настроить панель');
 const focused=locator=>locator.evaluate(element=>element===document.activeElement);
 await menu.press('Enter');
 assert.equal(await popup.getAttribute('data-popup'),'menu');
 assert.equal(await popup.locator('.chrome-menu-command').count(),3);
 assert.equal(await focused(refresh),true);
 await page.keyboard.press('ArrowDown');
 assert.equal(await focused(context),true);
 await page.keyboard.press('End');
 assert.equal(await focused(edit),true);
 await page.screenshot({path:`${output}/${id}-menu-keyboard.png`});
 await page.keyboard.press('Home');
 assert.equal(await focused(refresh),true);
 await page.keyboard.press('Escape');
 assert.equal(await popup.isHidden(),true);
 assert.equal(await focused(menu),true);

 await page.setViewportSize({width:288,height:320});
 await menu.click();
 await patch({contextSHA:'a'.repeat(72)});
 assert.equal(await focused(refresh),true);
 const bounds=await popup.evaluate(node=>{
  const {width,left,right,bottom}=node.getBoundingClientRect();
  return {width,left,right,bottom,viewport:innerWidth,height:innerHeight};
 });
 assert(bounds.width>0&&bounds.width<=264&&bounds.left>=0&&bounds.right<=bounds.viewport&&bounds.bottom<=bounds.height,JSON.stringify({id,bounds}));
 await page.screenshot({path:`${output}/${id}-menu-pointer.png`});
 await context.click();
 assert.equal(await popup.getAttribute('data-popup'),'context');
 assert.equal(await focused(close),true);
 assert.equal(await popup.locator('dd').filter({hasText:'a'.repeat(72)}).count(),1);
 assert.equal(await popup.getByText('Локальная ветка',{exact:true}).count(),1);
 assert(!await popup.innerText().then(text=>/FPS|мс|p95/.test(text)));
 await popup.screenshot({path:`${output}/${id}-context.png`});
 const contextBody=popup.locator('.chrome-popover-body');
 await page.keyboard.press('Tab');
 assert.equal(await focused(contextBody),true);
 await page.keyboard.press('End');
 await page.waitForFunction(()=>document.activeElement.scrollTop>0);
 await patch({checkout:false});
 await popup.getByText('Проект не привязан',{exact:true}).waitFor();
 assert.equal(await action('Подключить проект чата').isVisible(),true);
 await popup.screenshot({path:`${output}/${id}-unbound.png`});
 await page.keyboard.press('Escape');
 assert.equal(await focused(menu),true);
 await patch({checkout:true});

 await menu.press('Enter');
 const count=await page.evaluate(()=>window.settingsCalls.filter(([name])=>name==='get_state').length);
 await refresh.press('Enter');
 await page.waitForFunction(before=>window.settingsCalls.filter(([name])=>name==='get_state').length>before,count);
 assert.equal(await popup.isHidden(),true);
 assert.equal(await focused(menu),true);

 await menu.press('Enter');
 await edit.press('Enter');
 assert.equal(await menu.isDisabled(),true);
 assert.equal(await focused(page.locator('.layout-editing button').first()),true);
 await page.screenshot({path:`${output}/${id}-editing.png`});
 await page.keyboard.press('Escape');
 assert.equal(await menu.isEnabled(),true);
 assert.equal(await focused(menu),true);
 assert.equal(await page.evaluate(()=>window.settingsCalls.some(([name])=>name==='panel_save_layout')),false);

 await menu.click();
 await popup.waitFor();
 await page.mouse.click(2,2);
 assert.equal(await popup.isHidden(),true);
}

/** Exercise action feedback through the production controls and each host transport. */
async function verifyNotices(page,patch,id,host){
 const task=page.locator('.panel-task-notice'),feedback=page.locator('.panel-action-feedback');
 const message=feedback.locator('.panel-feedback-message'),close=feedback.getByRole('button',{name:'Закрыть',exact:true});
 const menu=page.getByRole('button',{name:'Меню панели',exact:true});
 const layoutEdit=page.locator('.chrome-popover').getByRole('button',{name:'Настроить панель'});
 const save=page.locator('.layout-editing').getByRole('button',{name:'Готово'});
 const errorText='Не удалось выполнить действие.';
 const longError='Сервис недоступен. Откройте Mimic, обновите панель и проверьте, что выбрана рабочая копия с подключённым профилем MobilePlatformInfrastructure.';
 await menu.waitFor();
 assert.equal(await task.isHidden(),true);
 assert.equal(await feedback.isHidden(),true);
 await page.setViewportSize({width:520,height:520});
 await patch({taskStatus:'failed',notices:[{id:'build-failed',taskID:'fixture-task',title:'Ошибка выполнения',body:'Сборка PaymentsApp'}]});
 await task.getByText(/Сборка PaymentsApp/).waitFor();
 assert.equal(await task.getAttribute('role'),'status');

 async function failSave(text){
  await patch({saveError:text});
  await menu.press('Enter');await layoutEdit.press('Enter');await save.press('Enter');
  await message.getByText(text,{exact:true}).waitFor();
  await page.keyboard.press('Escape');
 }
 await failSave(errorText);
 assert.equal(await feedback.getAttribute('data-tone'),'error');
 assert.equal(await close.isVisible(),true);
 const bands=await page.evaluate(()=>{
  const box=selector=>document.querySelector(selector).getBoundingClientRect();
  return {task:box('.panel-task-notice').bottom,feedback:box('.panel-action-feedback').top,document:box('.panel-grid').top};
 });
 assert(bands.task<=bands.feedback&&bands.feedback<bands.document,JSON.stringify(bands));
 await page.screenshot({path:`${output}/${id}-queue.png`});
 await close.focus();
 await patch({notices:[]});
 assert.equal(await close.evaluate(node=>document.activeElement===node),true);
 assert.equal(await task.innerText(),'Ошибка выполнения · Сборка PaymentsApp');
 await patch({readFailure:true});
 assert.equal(await message.innerText(),errorText+' · Состояние не удалось обновить');
 await close.press('Enter');
 assert.equal(await message.innerText(),'Состояние не удалось обновить');
 assert.equal(await close.isHidden(),true);
 assert.equal(await menu.evaluate(node=>document.activeElement===node),true);
 await patch({readFailure:false});
 assert.equal(await feedback.isHidden(),true);

 await page.setViewportSize({width:320,height:480});
 await failSave(longError);
 await close.focus();
 const narrow=await feedback.evaluate(node=>{
  const text=node.querySelector('p').getBoundingClientRect(),control=node.querySelector('button').getBoundingClientRect();
  return {row:node.getBoundingClientRect().right,text:text.right,control:control.right,wrapped:control.top>=text.bottom,scrollWidth:document.documentElement.scrollWidth,viewport:innerWidth};
 });
 assert(narrow.wrapped&&narrow.text<=narrow.row&&narrow.control<=narrow.row&&narrow.scrollWidth<=narrow.viewport,JSON.stringify(narrow));
 await feedback.screenshot({path:`${output}/${id}-long-focused.png`});
 await patch({lifecycle:{instanceID:'fixture-one',updateReserved:true}});
 await message.getByText(/Действия станут доступны после перезапуска/).waitFor();
 assert.equal(await close.isHidden(),true);
 assert.equal(await feedback.getAttribute('data-tone'),'neutral');
 await feedback.screenshot({path:`${output}/${id}-update.png`});
 await patch({lifecycle:{instanceID:'fixture-one',updateReserved:false}});
 // A successful action clears the older action failure, including when the attempt entered a popup.
 await patch({saveError:null});
 await menu.press('Enter');await layoutEdit.press('Enter');await save.press('Enter');
 await feedback.waitFor({state:'hidden'});

 const history=page.locator('.panel-chrome').getByRole('button',{name:'История',exact:true});
 const historyCard=page.locator('.history-card');
 await history.click();
 await historyCard.getByRole('button',{name:/Проверка проекта/}).click();
 const openDiagnostic=historyCard.getByRole('button',{name:'Разобрать ошибку',exact:true});
 const send=historyCard.locator('[data-action=diagnostic-send]').first();
 const delivery=historyCard.locator('.diagnostic-message');
 if(host==='opencode'){
  await patch({sendOutcome:'unknown'});
  await openDiagnostic.click();await send.click();
  await delivery.getByText(/OpenCode не подтвердил отправку/).waitFor();
  assert.equal(await page.evaluate(()=>window.fixtureSends),1);
  assert.equal(await send.isHidden(),true);
  await delivery.screenshot({path:`${output}/${id}-unconfirmed.png`});
  await patch({sendOutcome:'sent'});
 }
 await openDiagnostic.click();await send.click();
 await delivery.getByText('Диагностика отправлена в чат '+(host==='opencode'?'OpenCode':'Codex'),{exact:true}).waitFor();
 assert.equal(await send.isHidden(),true);
 assert.equal(await delivery.getAttribute('data-stage'),'sent');
 await delivery.screenshot({path:`${output}/${id}-confirmation.png`});
 await patch({checkout:false,notices:[]});
 await task.waitFor({state:'hidden'});
 assert.equal(await feedback.isHidden(),true);
}

async function assertFeedbackFits(popup,feedback){
 const bounds=await popup.boundingBox(),message=await feedback.boundingBox();
 assert(message.y>=bounds.y&&message.y+message.height<=bounds.y+bounds.height,
  'Inline feedback must stay visible without scrolling the controls');
}

// Mock the external host while keeping the shipped DOM and the actual Codex/OpenCode transports.
async function verifyPlacementCatalog(page,patch,id,appearance,width){
 const toolbar=page.locator('.panel-toolbar');
 const add=toolbar.getByRole('button',{name:'Добавить блок',exact:true});
 const done=toolbar.getByRole('button',{name:'Готово',exact:true});
 const catalog=page.getByRole('dialog',{name:'Добавить плашку'});
 const search=catalog.getByRole('searchbox',{name:'Поиск плашек'});
 async function beginEdit(){
  if(appearance==='tileGrid'){
   await page.getByRole('button',{name:'Меню панели',exact:true}).click();
   await page.getByRole('button',{name:'Настроить панель',exact:true}).click();
  }else await page.locator('.chrome-layout').click();
  await add.waitFor();
 }
 await beginEdit();
 {
  await add.press('Enter');
  await catalog.waitFor();
  assert(await search.evaluate(node=>document.activeElement===node));
  assert.equal(await catalog.getByRole('button',{name:'Добавить Задача и документы',exact:true}).count(),0);
  assert.equal(await catalog.getByRole('button',{name:'Добавить Макросы',exact:true}).count(),0);
  assert(await catalog.evaluate(node=>node.scrollWidth<=node.clientWidth+1&&node.getBoundingClientRect().bottom<=innerHeight));
  const viewport=catalog.locator('.placement-results');
  assert(await viewport.evaluate(node=>node.scrollHeight>node.clientHeight));
  const actionGap=await viewport.locator('.placement-option').evaluateAll(rows=>Math.min(...rows.map(row=>{
   const label=row.querySelector('span').getBoundingClientRect(),action=row.querySelector('button').getBoundingClientRect();
   return action.left-label.right;
  })));
  assert(actionGap>=12,'The result label and action must stay in separate columns');
  if(appearance!=='tileGrid'){
   const rail=catalog.locator('.retro-scrollbar');
   await rail.waitFor();
   const sizes=await rail.evaluate(node=>{
    const track=node.querySelector('.retro-scroll-track'),thumb=node.querySelector('.retro-scroll-thumb'),scroll=node.previousElementSibling;
    return [thumb.getBoundingClientRect().height,Math.min(track.clientHeight,Math.max(17,track.clientHeight*scroll.clientHeight/scroll.scrollHeight))];
   });
   assert(Math.abs(sizes[0]-sizes[1])<=1);
  }
  await catalog.screenshot({path:`${output}/${id}-${width}.png`});
  await search.fill('нет такого инструмента');
  await catalog.getByText('Ничего не найдено.',{exact:true}).waitFor();
  await search.press('Escape');
  assert(await catalog.isHidden());
  assert(await add.evaluate(node=>document.activeElement===node));
 }
 await add.click();
 await search.fill('AI');
 const result=catalog.getByRole('button',{name:'Добавить AI',exact:true});
 await result.hover();
 assert(await result.evaluate(node=>node.matches(':hover')));
 if(appearance==='tileGrid'&&id==='codex-b-light'){
  await patch({usageAppearance:'windowsXP'});
  assert.equal(await search.inputValue(),'AI');
  assert(await search.evaluate(node=>document.activeElement===node));
  await patch({usageAppearance:appearance});
 }
 const bounds=await result.boundingBox();
 assert(bounds);
 await page.mouse.move(bounds.x+bounds.width/2,bounds.y+bounds.height/2);
 await page.mouse.down();
 assert(await result.evaluate(node=>node.matches(':active,[data-pressed]')));
 await page.mouse.move(2,2);
 await page.mouse.up();
 assert(await result.isVisible(),'Releasing outside the button must not place a tile');
 await result.press('Enter');
 await catalog.getByText('Ничего не найдено.',{exact:true}).waitFor();
 assert.equal(await page.evaluate(()=>window.settingsCalls.some(([name])=>name==='panel_save_layout')),false);
 await search.press('Escape');
 await patch({layoutConflict:true});
 await done.click();
 const reload=toolbar.getByRole('button',{name:'Отбросить черновик и загрузить сохранённую',exact:true});
 await reload.waitFor();
 assert(await done.isDisabled());
 assert.equal(await page.evaluate(()=>window.settingsFixture.state.layout.rows.some(row=>row.slots.includes('ai'))),false);
 await patch({layoutConflict:false});
 await reload.click();
 await add.click();
 await search.fill('AI');
 await catalog.getByRole('button',{name:'Добавить AI',exact:true}).press('Enter');
 await search.press('Escape');
 await done.click();
 await page.waitForFunction(()=>window.settingsFixture.state.layout.rows.some(row=>row.slots.includes('ai')));
 assert.equal(await page.evaluate(()=>window.settingsCalls.some(([name])=>/^run_/.test(name))),false);

 await patch({catalogAll:true});
 await beginEdit();
 await add.click();
 await catalog.getByText('Все доступные плашки уже добавлены.',{exact:true}).waitFor();
 assert(await search.isHidden());
 await page.keyboard.press('Escape');
 assert(await add.isVisible());
}

async function verifyUsage(page, patch, id){
 const card=page.locator('[data-block="ai"]');
 await page.setViewportSize({width:552,height:650});
 await patch({usageLayout:'mini'});
 const points=Array.from({length:31},(_,index)=>({date:Date.UTC(2026,9,index+1,12),tokens:index===30?1200000:index===29?2000000:index===0?0:(index+1)*10000}));
 const weekly={period:'weekly',fraction:0.4,percent:40,reset:'Сброс: 3 нояб.',resetDetail:'Сброс: 3 нояб., 16:00',forecast:'Лимит ≈ 1 нояб., 17:30 · ≈50% сверх лимита к сбросу',tone:'error',stale:false,tick:0.6,symbol:'flame.fill'};
 const status={plan:'Pro',updated:'Обновлено: 16:42',retry:null,emptyStatus:'Нет данных',status:null,error:null,refreshing:false,dashboard:false};
 const active={...status,id:'codex',name:'Codex',percentage:'40%',windows:[weekly],points,showsTrend:true,today:1200000};
 const other={...status,id:'claude',name:'Claude Code',percentage:'—',windows:[],points:[],showsTrend:false,today:null};
 const glm={...other,id:'glm',name:'GLM',dashboard:true};
 const value=provider=>({activeProvider:provider.id,providers:[provider,other,glm]});
 async function checkChartInteraction(surface){
  const button=surface.getByRole('button',{name:/Показать тренд/});
  const popup=surface.locator('.usage-detail');
  await button.hover();
  await popup.waitFor();
  await page.mouse.move(1,1);
  await popup.waitFor({state:'hidden'});
  await button.focus();
  await button.press('Space');
  await popup.waitFor();
  assert(await popup.locator('.usage-plot').evaluate(node=>document.activeElement===node));
  await page.keyboard.press('Escape');
  await popup.waitFor({state:'hidden'});
  assert(await button.evaluate(node=>document.activeElement===node));
 }
 async function checkNoMeasurements(surface,compact){
  const empty={...active,windows:[],points:[],showsTrend:false,emptyStatus:'Нет данных'};
  const provider=surface.locator('[data-provider=codex]');
  await patch({aiUsage:value(empty)});
  await provider.locator('.usage-balance').first().waitFor({state:'detached'});
  await provider.locator('.usage-trend-trigger').waitFor({state:'detached'});
  assert(await provider.getByText('Нет данных',{exact:true}).count()>0);
  assert.equal(await provider.locator('.usage-balance').count(),0);
  assert.equal(await provider.locator('.usage-trend-trigger').count(),0);
  await patch({aiUsage:value({...empty,refreshing:true,emptyStatus:'Обновление лимитов'})});
  await provider.getByText('Обновление лимитов',{exact:true}).waitFor();
  if(compact)assert.equal(await surface.locator('[data-usage-control=refresh]').count(),0);
  else assert(await surface.getByRole('button',{name:'Обновление лимитов'}).isDisabled());
  const error='Не удалось обновить лимиты. Повторим позже.';
  await patch({aiUsage:value({...empty,error,emptyStatus:error})});
  await provider.getByText(error,{exact:true}).waitFor();
  await patch({aiUsage:value(active)});
 }
 await patch({aiUsage:value(active)});
 let compact=card.locator('.usage-card[data-size=mini]');
 await compact.waitFor();
 assert.equal(await compact.locator('.usage-provider').count(),1);
 assert.equal(await card.evaluate(node=>node.offsetHeight),160);
 assert((await card.boundingBox()).width<280,'Mini occupies a single half of the regular grid');
 assert.match(await compact.innerText(),/Сегодня.*1,2.*млн.*40% осталось/s);
 const track=compact.locator('.usage-track');
 const retro=id.endsWith('win95')||id.endsWith('xp');
 assert.equal(Math.round((await track.boundingBox()).height),retro?13:6);
 const measures=await track.evaluate(node=>{
  const track=node.getBoundingClientRect(),fill=node.querySelector('.usage-balance').getBoundingClientRect(),tick=node.querySelector('.usage-tick').getBoundingClientRect();
  return {width:track.width,fill:fill.width,tick:tick.left-track.left};
 });
 const inset=retro?3:0;
 assert(Math.abs((measures.width-2*inset)*0.4-measures.fill)<1,JSON.stringify(measures));
 assert(Math.abs((measures.width-2*inset)*0.6+inset-1-measures.tick)<1,JSON.stringify(measures));
 assert(await compact.locator('.usage-window-footer').evaluate(footer=>{
  return footer.closest('.panel-block').getBoundingClientRect().bottom-footer.getBoundingClientRect().bottom>=6;
 }), 'The reset date fits inside the 160px card');
 await card.screenshot({path:`${output}/${id}-mini-risk.png`});
 const trend=compact.getByRole('button',{name:/Показать тренд/});
 const detail=compact.locator('.usage-detail');
 await trend.hover();
 await detail.waitFor();
 assert.match(await detail.locator('.usage-detail-head span').getAttribute('aria-label'),/2\D000\D000/);
 await detail.locator('.usage-chart-column').last().hover();
 assert.match(await detail.locator('.usage-detail-head span').getAttribute('aria-label'),/1\D200\D000/);
 await card.locator('.block-title').hover();
 await detail.waitFor({state:'hidden'});
 await trend.press('Enter');
 await detail.waitFor();
 await page.keyboard.press('Home');
 assert.match(await detail.locator('.usage-detail-head span').getAttribute('aria-label'),/0 токенов/);
 await page.keyboard.press('ArrowRight');
 assert.match(await detail.locator('.usage-detail-head span').getAttribute('aria-label'),/20\D000/);
 await detail.screenshot({path:`${output}/${id}-selected.png`});
 if(id==='codex-b-light'){
  await patch({usageAppearance:'windowsXP'});
  assert(await detail.isVisible());
  assert.match(await detail.locator('.usage-detail-head span').getAttribute('aria-label'),/20\D000/);
  assert(await detail.locator('.usage-plot').evaluate(node=>node===document.activeElement));
  await patch({usageAppearance:'tileGrid'});
 }
 await page.keyboard.press('Escape');
 await detail.waitFor({state:'hidden'});
 assert(await trend.evaluate(node=>node===document.activeElement));
 const meter=compact.getByRole('button',{name:/40% осталось/});
 await meter.press('Enter');
 const help=compact.getByRole('dialog',{name:/40% осталось/});
 await help.waitFor();
 assert.match(await help.innerText(),/Серая отметка.*равномерном расходе/);
 await help.screenshot({path:`${output}/${id}-pace.png`});
 await page.keyboard.press('Escape');
 await help.waitFor({state:'hidden'});
 assert(await meter.evaluate(node=>node===document.activeElement));
 await checkChartInteraction(compact);
 await checkNoMeasurements(compact,true);

 await patch({usageLayout:'full',aiUsage:value(active)});
 const full=card.locator('.usage-card[data-size=full]');
 await full.waitFor();
 assert.deepEqual(await full.locator('.usage-provider').evaluateAll(nodes=>nodes.map(node=>node.dataset.provider)),['codex','claude']);
 await page.mouse.move(0,0);
 assert.equal(await card.evaluate(node=>node.offsetHeight),160);
 await card.screenshot({path:`${output}/${id}-full.png`});
 await checkChartInteraction(full);
 await checkNoMeasurements(full,true);
 const session={...weekly,period:'session',fraction:0.67,percent:67,tick:null,symbol:null,tone:'normal'};
 await patch({aiUsage:value({...active,windows:[session,weekly],showsTrend:false})});
 assert.equal(await full.locator('.usage-track').count(),2);
 assert.equal(await full.locator('.usage-trend-trigger').count(),0);
 const healthy={...weekly,forecast:'≈40% останется к сбросу',symbol:null,tick:null,tone:'normal'};
 await patch({aiUsage:value({...active,windows:[healthy]})});
 assert.equal(await full.locator('.usage-tick').count(),0);
 assert.equal(await full.locator('.usage-balance').count(),1);
 const close={...weekly,forecast:'≈96% будет использовано к сбросу',symbol:'exclamationmark.triangle',tone:'warning'};
 await patch({aiUsage:value({...active,windows:[close]})});
 assert.equal(await full.locator('.usage-tick').count(),1);
 const spent={...weekly,forecast:'Лимит исчерпан',fraction:0,percent:0,tick:null};
 await patch({aiUsage:value({...active,windows:[spent]})});
 assert.equal(await full.locator('.usage-tick').count(),0);
 assert.equal(await full.locator('.usage-balance').evaluate(node=>node.getBoundingClientRect().width),0);
 const stale={...weekly,reset:'Время сброса неизвестно',forecast:'Данные устарели',tone:'muted',stale:true,tick:null,symbol:null};
 await patch({aiUsage:value({...active,windows:[stale],status:'Данные устарели'})});
 assert.equal(await full.locator('.usage-tick').count(),0);
 assert.equal(await full.locator('.usage-warning').count(),0);
 assert.equal(await full.locator('.usage-balance').count(),1);
 assert.match(await full.innerText(),/Время сброса неизвестно/);
 await patch({aiUsage:value({...active,today:null,points:[]})});
 assert.match(await full.innerText(),/Сегодня · —/);
 assert.equal(await full.locator('.usage-trend-trigger').count(),0);

 await card.locator('.block-title').press('Enter');
 const extended=card.locator('.usage-card[data-size=extended]');
 await extended.waitFor();
 await patch({aiUsage:value(active)});
 await checkChartInteraction(extended);
 await checkNoMeasurements(extended,false);
 await patch({aiUsage:value({...active,windows:[],points:[],refreshing:true,showsTrend:false,emptyStatus:'Обновление лимитов'})});
 assert(await extended.getByRole('button',{name:'Обновление лимитов'}).isDisabled());
 await patch({aiUsage:value({...active,windows:[],points:[],error:'Не удалось обновить лимиты. Повторим позже.',showsTrend:false})});
 await extended.getByText('Не удалось обновить лимиты. Повторим позже.',{exact:true}).waitFor();
 assert.equal(await extended.locator('.usage-balance').count(),0);
 await page.setViewportSize({width:320,height:540});
 await card.screenshot({path:`${output}/${id}-extended-error.png`});
 assert(await card.evaluate(node=>node.scrollWidth<=node.clientWidth+1));
 const refresh=extended.getByRole('button',{name:'Обновить',exact:true});
 await refresh.press('Enter');
 await page.waitForFunction(()=>window.settingsCalls.some(([name,args])=>name==='panel_refresh_ai_usage'&&args.manual&&args.providers.join()==='codex'));
 await extended.getByRole('button',{name:/Claude Code/}).press('Enter');
 await page.waitForFunction(()=>window.settingsCalls.some(([name,args])=>name==='panel_refresh_ai_usage'&&!args.manual&&args.providers.join()==='claude'));
 await patch({aiUsage:value({...active,windows:[session,weekly],showsTrend:false})});
 await extended.locator('.usage-balance').first().waitFor();
 assert.equal(await extended.locator('.usage-balance').count(),2);
}

async function verifyCleanup(page,patch,id){
 const card=page.locator('[data-block=cleanup]');
 const mode=name=>card.locator('.cleanup-'+name+'[data-visible]');
 const launcher=card.locator('[data-cleanup-tool=derivedDataCleanup]');
 const full=card.locator('[data-cleanup-tool=fullCleanup]');
 const cancel=card.getByRole('button',{name:'Отменить',exact:true});
 const requests=()=>page.evaluate(()=>window.settingsCalls.filter(([name])=>name==='panel_run_tool'));
 const geometry=()=>card.evaluate(node=>[node.offsetLeft,node.offsetTop,node.offsetWidth,node.offsetHeight]);
 for(const width of [520,320]){
  await page.setViewportSize({width,height:520});
  await mode('ready').waitFor();
  await page.waitForFunction(()=>{
   const node=document.querySelector('[data-block=cleanup]'),parent=node.parentElement;
   return Math.abs(node.offsetWidth-(parent.clientWidth-parseFloat(getComputedStyle(parent).columnGap))/2)<=1;
  });
  assert.equal((await geometry())[3],160);
  const bounds=await card.evaluate(node=>{
   const parent=node.parentElement;
   const inner=parent.clientWidth-parseFloat(getComputedStyle(parent).columnGap);
   return {actual:node.offsetWidth,expected:inner/2,overflow:node.scrollWidth>node.clientWidth};
  });
  assert(Math.abs(bounds.actual-bounds.expected)<=1&&!bounds.overflow,JSON.stringify(bounds));
 }
 const envelope=await geometry();
 assert(await card.locator('.retro-caption').isHidden());
 await launcher.hover();
 assert(await launcher.evaluate(node=>node.matches(':hover')));
 const point=await launcher.boundingBox();
 await page.mouse.move(point.x+point.width/2,point.y+point.height/2);
 await page.mouse.down();
 assert(await launcher.evaluate(node=>node.matches(':active,[data-pressed]')));
 await page.mouse.move(1,1);
 await page.mouse.up();
 assert.equal((await requests()).length,0);
 await launcher.focus();
 assert(await launcher.evaluate(node=>document.activeElement===node));

 await patch({cleanupLocked:true});
 assert(await launcher.isDisabled()&&await full.isDisabled());
 await launcher.evaluate(button=>button.click());
 assert.equal((await requests()).length,0);
 await patch({cleanupLocked:false});
 await launcher.press('Enter');
 await mode('active').waitFor();
 const [[,request]]=await requests();
 assert.equal(request.actionID,'cleanup-derived');
 const running={id:request.requestID,toolID:'derivedDataCleanup',phase:'running',canCancel:true,progress:{unit:'entries',completed:4,total:10}};
 await patch({cleanup:{busyElsewhere:false,active:running}});
 assert.deepEqual(await card.getByRole('progressbar').evaluate(node=>[node.value,node.max]),[4,10]);
 assert.match(await mode('active').innerText(),/4 из 10/);
 const track=await card.getByRole('progressbar').boundingBox();
 assert((await cancel.boundingBox()).y-track.y-track.height>=8);
 assert.deepEqual(await geometry(),envelope);
 await card.screenshot({path:`${output}/${id}-running.png`});
 await patch({cleanup:{busyElsewhere:false,active:{...running,phase:'blocked'}}});
 await mode('active').getByText('Xcode не закрыт',{exact:true}).waitFor();
 await cancel.press('Enter');
 await mode('result').getByText('− Отменено',{exact:true}).waitFor();
 assert.equal(await page.evaluate(id=>window.settingsCalls.filter(([name,args])=>name==='cancel_local_task'&&args.taskID===id).length,request.requestID),1);
 await patch({cleanup:{busyElsewhere:true}});
 await mode('elsewhere').getByText('Очистка выполняется в другой копии',{exact:true}).waitFor();
 assert(await cancel.isHidden()&&await launcher.isHidden());
 await patch({cleanup:{busyElsewhere:false}});
 await full.press('Enter');
 await mode('active').waitFor();
 const [, [,fullRequest]]=await requests();
 assert.equal(fullRequest.actionID,'cleanup-all');
 await patch({cleanup:{busyElsewhere:false,result:{id:fullRequest.requestID,status:'failed',toolID:'fullCleanup',finishedAtMS:Date.now()}}});
 await mode('result').getByText(/Ошибка/).waitFor();
 assert.deepEqual(await geometry(),envelope);
 await card.screenshot({path:`${output}/${id}-error.png`});
 await patch({cleanup:{busyElsewhere:false,result:{id:crypto.randomUUID(),status:'succeeded',toolID:'fullCleanup',finishedAtMS:Date.now()}}});
 await mode('result').getByText(/Успешно/).waitFor();
 assert.deepEqual(await geometry(),envelope);
}

async function buildHostFixture(packaged){
 const sdk=`
  export class App {
   async connect(){}
   getHostContext(){return {};}
   getHostCapabilities(){return {};}
   async updateModelContext(){}
   async callServerTool({name,arguments:args}){return window.callSettingsFixture(name,args);}
  }
  export class OpenAIExtensions {
   message={send:async()=>window.sendSettingsFixture()};
  }
  export function applyDocumentTheme(){}
  export function applyHostStyleVariables(){}
 `;
 const bundle=await build({entryPoints:['panel.ts'],bundle:true,write:false,format:'iife',plugins:[{
  name:'settings-fixture-host',
  setup(api){
   api.onResolve({filter:/^(@modelcontextprotocol\/ext-apps|@openai\/mcp-extensions\/app)$/},()=>({path:'host',namespace:'settings-fixture'}));
   api.onLoad({filter:/.*/,namespace:'settings-fixture'},()=>({contents:sdk,loader:'js'}));
   api.onLoad({filter:/\/panel\.ts$/},async({path})=>({
    contents:await readFile(path,'utf8')+'\nObject.assign(window,{settingsFixture:{state:fixtureState,tool:fixtureTool,refresh,catalog,isRefreshing:()=>refreshingState}});',
    loader:'ts',resolveDir:new URL('.',import.meta.url).pathname
   }));
  }
 }]});
 return packaged.slice(0,packaged.lastIndexOf('<script>'))+'<script>'+bundle.outputFiles[0].text.replaceAll('</script','<\\/script')+'</script></body></html>';
}

function installFixture({host,appearance,usageOnly,cleanupOnly}){
 const calls=[];
 let originalContext,readFailure=false,saveError=null,layoutConflict=false,sendOutcome="sent";
 window.fixtureSends=0;
 window.sendSettingsFixture=async()=>{window.fixtureSends++;return sendOutcome;};
 const privateReply=data=>({content:[],_meta:{'mimic/private':structuredClone(data)}});
 const call=async(name,args)=>{
  while(!window.settingsFixture)await new Promise(resolve=>setTimeout(resolve,5));
  const {state,tool}=window.settingsFixture;
  if(!originalContext){
   originalContext=structuredClone(state.context);
   state.tasks=[];state.builds=[];state.runs=[];
   state.codexAppearance={version:1,selection:appearance,revision:1};
   state.layout={version:1,revision:1,rows:[{id:'settings-fixture',slots:['workItem',null]}]};
   if(usageOnly)state.layout={version:1,revision:1,rows:[{id:'usage-fixture',slots:['ai',null]}]};
   if(cleanupOnly)state.layout={version:1,revision:1,rows:[{id:'cleanup-fixture',slots:['cleanup',null]},{id:'peer',slots:['builds']}]};
   state.delivery={native:{version:'1.99.0',build:'410'}};
  }
  calls.push([name,args]);
 if(name==='panel_refresh_ai_usage')return privateReply({accepted:true});
  if(name==='panel_poll_state')return privateReply({changed:true,revision:String(calls.length),state});
  if(name==='get_state'||name==='open_panel'){
   if(readFailure)return {content:[],isError:true,structuredContent:{message:'Unavailable',code:'unavailable'}};
   const {codexAppearance,profileImport,aiUsage,...publicState}=structuredClone(state);
   return {content:[],structuredContent:publicState,_meta:{'mimic/workspace':{codexAppearance,profileImport}}};
  }
  if(name==='panel_save_layout'){
   if(layoutConflict)return {content:[],isError:true,_meta:{'mimic/private':{code:'layoutConflict',message:'Раскладка изменилась'}}};
   if(saveError)return {content:[],isError:true,_meta:{'mimic/private':{code:'action',message:saveError}}};
   state.layout={...args.layout,revision:state.layout.revision+1};
   return privateReply(state.layout);
  }
  if(name==='get_task_diagnostic'){
   const task=state.tasks.find(item=>item.id===args.taskID);
   return {content:[],structuredContent:{task,text:'',outputUnavailable:true,truncated:false,analysisPrompt:'Контекст тестовой задачи'}};
  }
  if(name==='panel_setup'){
   return await new Promise(resolve=>{
    window.releaseSettingsSetup=()=>{delete window.releaseSettingsSetup;resolve(privateReply({done:true}));};
   });
  }
  if(name==='panel_set_appearance'){
   return await new Promise(resolve=>{
    window.releaseSettingsAppearance=success=>{
     delete window.releaseSettingsAppearance;
     if(!success){
      resolve({content:[],isError:true,_meta:{'mimic/private':{code:'appearanceSave',message:'Не удалось сохранить оформление. Повторите выбор.'}}});
      return;
     }
     state.codexAppearance={version:1,selection:args.appearance,revision:state.codexAppearance.revision+1};
     resolve(privateReply({codexAppearance:state.codexAppearance}));
    };
   });
  }
  const value=await tool(name,args);
  return name.startsWith('panel_')?privateReply(value):{content:[],structuredContent:structuredClone(value)};
 };
 window.settingsCalls=calls;window.callSettingsFixture=call;
 window.changeSettingsFixture=async patch=>{
  const {state,refresh,isRefreshing}=window.settingsFixture;
  while(isRefreshing())await new Promise(resolve=>setTimeout(resolve,5));
  if(patch.checkout!==undefined){
   state.context=patch.checkout?originalContext:null;
   state.needsBinding=!patch.checkout;
  }
  if(patch.contextSHA&&state.context)state.context={...state.context,sha:patch.contextSHA};
  if('aiUsage' in patch)state.aiUsage=patch.aiUsage;
  if('cleanup' in patch)state.cleanup=patch.cleanup;
  if('cleanupLocked' in patch)state.checkoutLocked=patch.cleanupLocked;
  if(patch.usageAppearance)state.codexAppearance={...state.codexAppearance,selection:patch.usageAppearance,revision:state.codexAppearance.revision+1};
  if(patch.usageLayout)state.layout={version:1,revision:state.layout.revision+1,rows:[{id:'usage-fixture',slots:patch.usageLayout==='mini'?['ai',null]:['ai']}]};
  if('notices' in patch)state.notices=patch.notices;
  if('lifecycle' in patch)state.lifecycle=patch.lifecycle;
  if('readFailure' in patch)readFailure=patch.readFailure;
  if('saveError' in patch)saveError=patch.saveError;
  if('layoutConflict' in patch)layoutConflict=patch.layoutConflict;
  if(patch.catalogAll){
   const {catalog}=window.settingsFixture;
   state.layout={version:1,revision:state.layout.revision+1,rows:catalog.filter(tile=>tile!=='macros').map(tile=>({id:'all-'+tile,slots:tile==='cleanup'?[tile,null]:[tile]}))};
  }
  if('sendOutcome' in patch)sendOutcome=patch.sendOutcome;
  if(patch.taskStatus)state.tasks=[{id:'fixture-task',title:'Проверка проекта',status:patch.taskStatus,createdAt:new Date().toISOString(),
   actionID:'prepare',context:state.context,error:'Вывод задачи не сохранён.',terminalAvailable:false,diagnosticAvailable:true,canCancel:false}];
  if(patch.profileImport)state.profileImport=patch.profileImport;
  if(patch.delivery)state.delivery=patch.delivery;
  if(patch.toolsUnavailable){
   state.actions=[];
   state.layout={version:1,revision:2,rows:[{id:'setup-empty-fixture',slots:['utils',null]}]};
  }
  await refresh(false,!!usageOnly);
 };
 if(host==='opencode')window.mimicOpenCode={call,sendMessage:window.sendSettingsFixture,openLink:async()=>{},onVisibility(callback){queueMicrotask(()=>callback(true));}};
}
