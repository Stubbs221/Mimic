// Created by Василий Маслов on 16.10.2026.
import assert from 'node:assert/strict';
import {build} from 'esbuild';
import {readFile,mkdir} from 'node:fs/promises';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';

const {chromium}=createRequire(import.meta.url)(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const field=(id,title,kind,options={})=>({id,title,kind,required:false,defaultValue:'',advanced:false,secret:false,...options});
const variant=(id,fields)=>({id,title:id,fields});
const action=(id,title,usesUID,returnsUID,group,variants)=>({id,title,usesUID,returnsUID,group,variants,hint:''});
const definition={id:'fixture',title:'Test Preconditions',actions:[
 action('find','Найти UID',false,true,'Аккаунт и вход',[variant('email',[field('email','Email','text',{required:true})]),variant('phone',[field('phone','Телефон','text',{required:true})])]),
 action('authCode','Получить код авторизации',false,false,'Аккаунт и вход',[variant('default',[field('phone','Телефон','text',{required:true})])]),
 action('subscription','Выдать подписку',true,false,'Подписки',[variant('default',[
  field('finish_time','Дата','datetime'),
  field('subscription_id','Подписка / ID','integer',{defaultValue:'6',customChoice:true,choices:[{title:'Пресет профиля',value:'17'}]}),
  field('ps_key','Источник продления','text',{advanced:true})
 ])]),
 action('cancelRenewal','Отменить автопродление',true,false,'Подписки',[variant('default',[])]),
 action('money','Пополнить баланс',true,false,'Баланс',[variant('default',[field('amount','Сумма','integer',{required:true})])])
]};
const bundle=await build({entryPoints:['service-tool.ts'],bundle:true,write:false,format:'iife',globalName:'fixtureModule'});
const strings=JSON.parse(await readFile('ru.json','utf8'));
const tokens=JSON.parse(await readFile('../Sources/MimicCore/Resources/panel-design-tokens.json','utf8'));
const variables=Object.entries(tokens.palettes.light).map(([key,value])=>'--mimic-'+key+':'+value).join(';');
const css=(await Promise.all(['panel.css','ui-kit.css','themes/retro-common.css','themes/windows95.css','themes/windows-xp.css'].map(p=>readFile(p,'utf8')))).join('\n');
function fixture(definition,strings) {
 const t=key=>strings[key]??key,calls=[];
 let state={uid:'',drafts:{},recent:[],result:null},context={namespace:'',appVersion:'456',profileRevision:'r1',sourceRevision:'initial'};
 let finish,opens=0;
 const call=async(name,args)=>{
  calls.push([name,structuredClone(args)]);
  switch(name){
   case 'panel_service_configuration':return structuredClone({tool:definition,context,state});
   case 'panel_service_save':state={...state,uid:args.uid,drafts:args.drafts};return structuredClone(state);
   case 'panel_service_run':{
    if(args.actionID==='cancelRenewal')return new Promise(resolve=>{finish=resolve;});
    const finding=args.actionID==='find';
    const authCode=args.actionID==='authCode';
    const result={phase:'success',requestID:args.requestID,namespace:context.namespace,actionID:args.actionID,variantID:args.variantID,uid:finding?'':args.uid,subscriptionID:args.actionID==='subscription'?(args.parameters.subscription_id??'6'):undefined,secretPayload:authCode,data:authCode?'123456':finding?{uid:'777',email:'fixture@example.test',code:'fixture-code'}:{result:'ok',session:'fixture-session'}};
    state={...state,uid:finding?'777':state.uid,result};return result;
   }
   default:throw Error(name);
  }
 };
 const panel=new fixtureModule.ServiceToolPanel(definition,call,t);
 const attach=present=>panel.update(document.querySelector('#host'),context.sourceRevision,{present,open:()=>{opens++;attach(true);}});
 attach(false);
 window.fixture={
  panel,calls,get opens(){return opens;},
  change(namespace,uid=''){context={...context,namespace,sourceRevision:namespace};state={uid,drafts:{},recent:[],result:null};return panel.refresh();},
  finish(){finish({phase:'success',requestID:'late',actionID:'cancelRenewal',variantID:'default',uid:'777',data:{result:'ok'}});}
 };
}
const html='<!doctype html><meta charset=utf-8><style>:root{'+variables+'}body{padding:16px;font-family:-apple-system,sans-serif}#tile{box-sizing:border-box;width:258px;height:160px}'+css+'</style><main id="app"><section class="card panel-block mini" id="tile"><button class="block-title">Service fixture</button><div class="block-summary" id="host"></div></section></main><script>'+bundle.outputFiles[0].text+'</script><script>('+fixture.toString()+')('+JSON.stringify(definition)+','+JSON.stringify(strings)+');</script>';
const server=createServer((_req,res)=>{res.setHeader('content-type','text/html');res.end(html);});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const output=process.env.MIMIC_SERVICE_OUTPUT??'/private/tmp/MimicServiceTools-20261115/web';
await mkdir(output,{recursive:true});
let browser;
try {
 browser=await chromium.launch({headless:true,channel:'chrome'});
 const page=await browser.newPage({viewport:{width:650,height:650}});
 await page.goto('http://127.0.0.1:'+server.address().port);
 await page.waitForFunction(()=>window.fixture.panel.config!==null);
 const uid=page.getByRole('textbox',{name:'UID',exact:true});
 const commands=page.getByRole('combobox',{name:'Действие',exact:true});
 const subscriptionID=page.getByRole('textbox',{name:'ID подписки',exact:true});
 const execute=page.getByRole('button',{name:'Выдать подписку',exact:true});
 const runCount=()=>page.evaluate(()=>window.fixture.calls.filter(([name])=>name==='panel_service_run').length);

 await page.getByRole('button',{name:strings['service.addEnvironment']}).click();
 assert.equal(await page.evaluate(()=>window.fixture.opens),1);
 await page.getByRole('button',{name:strings['service.openEnvironment']}).click();
 await uid.fill('482096');
 assert.deepEqual(await commands.locator('optgroup').evaluateAll(groups=>groups.map(x=>x.label)),['Аккаунт и вход','Подписки','Баланс']);
 await commands.selectOption('subscription');
 assert.equal(await execute.isEnabled(),false);
 await page.getByRole('button',{name:'Дополнительно'}).click();
 await page.getByRole('dialog').getByRole('textbox',{name:'ID подписки',exact:true}).fill('17');
 await page.keyboard.press('Escape');
 assert.equal(await page.getByRole('dialog').isVisible(),false);
 await page.evaluate(()=>window.fixture.change('fixture-first'));
 assert.equal(await uid.inputValue(),'482096');
 assert.equal(await subscriptionID.inputValue(),'17');
 assert.equal(await runCount(),0);
 assert.equal(await execute.isEnabled(),true);
 await page.getByRole('textbox',{name:'Дата окончания',exact:true}).fill('invalid');
 assert.equal(await execute.isEnabled(),false);
 await page.getByRole('textbox',{name:'Дата окончания',exact:true}).fill('2026-11-30T12:00:00Z');
 await execute.click();
 await page.getByRole('button',{name:'Детали',exact:true}).click();
 const details=page.getByRole('dialog');
 assert.ok((await details.textContent()).includes('ID подписки: 17'));
 assert.ok(!(await details.textContent()).includes('fixture-session'));
 assert.equal(await details.getByRole('button',{name:'Копировать',exact:true}).isEnabled(),false);
 await details.getByRole('checkbox').check();
 assert.ok((await details.textContent()).includes('fixture-session'));
 await page.keyboard.press('Escape');
 await uid.fill('482097');
 await page.getByRole('button',{name:'Прошлый результат',exact:true}).click();
 assert.ok((await details.textContent()).includes('UID 482096'));
 await page.keyboard.press('Escape');
 const requests=await page.evaluate(()=>window.fixture.calls.filter(([name])=>name==='panel_service_run').map(([,args])=>args));
 assert.equal(requests[0].uid,'482096');
 assert.equal(requests[0].parameters.subscription_id,'17');

 await commands.selectOption('find');
 assert.equal(await uid.isVisible(),false);
 await page.getByRole('textbox',{name:'Email'}).fill('fixture@example.test');
 await page.getByRole('button',{name:'Найти UID',exact:true}).click();
 await page.getByRole('button',{name:'Детали',exact:true}).waitFor();
 await commands.selectOption('subscription');
 assert.equal(await uid.inputValue(),'777');
 assert.equal(await subscriptionID.inputValue(),'17');
 await commands.selectOption('cancelRenewal');
 await page.getByRole('button',{name:'Отменить автопродление',exact:true}).click();
 await page.waitForFunction(()=>window.fixture.calls.filter(([name])=>name==='panel_service_run').length===3);
 await page.evaluate(async()=>{await window.fixture.change('fixture-second','111');window.fixture.finish();});
 assert.equal(await uid.inputValue(),'111');
 assert.equal(await page.getByRole('button',{name:'Прошлый результат',exact:true}).isVisible(),false);
 await commands.selectOption('subscription');
 assert.equal(await subscriptionID.inputValue(),'6');
 assert.equal(await runCount(),3);

 let count=0;
 for(const theme of ['tileGrid','windows95','windowsXP']) for(const width of [258,528]) {
  await page.evaluate(({theme,width})=>{
   const root=document.documentElement,tile=document.querySelector('#tile');
   root.dataset.theme='light';root.dataset.appearance=theme;root.dataset.retro=String(theme!=='tileGrid');
   root.style.setProperty('--bootstrap-text-scale','1');
   tile.style.width=width+'px';tile.style.height='160px';
  },{theme,width});
  const bounds=await page.locator('.service-tool').evaluate(host=>{
   const tile=host.closest('#tile').getBoundingClientRect();
   return Array.from(host.querySelectorAll('input,select,button')).filter(n=>n.getClientRects().length)
    .map(n=>[n.getAttribute('aria-label')??n.textContent,n.getBoundingClientRect().toJSON(),tile.toJSON()]);
  });
  for(const entry of bounds){
   const [,control,tile]=entry;
   assert.ok(control.left>=tile.left-1&&control.right<=tile.right+1&&control.top>=tile.top-1&&control.bottom<=tile.bottom+1,JSON.stringify({theme,width,entry}));
  }
  count++;
 }
 await page.locator('#tile').screenshot({path:output+'/service-full.png'});
 await commands.selectOption('authCode');
 await page.getByRole('textbox',{name:'Телефон',exact:true}).fill('79000000000');
 await page.getByRole('button',{name:'Получить код авторизации',exact:true}).click();
 await page.getByRole('button',{name:'Детали',exact:true}).click();
 assert.ok(!(await details.textContent()).includes('123456'));
 await details.getByRole('checkbox').check();
 assert.ok((await details.textContent()).includes('123456'));
 console.log('ServiceTool PASS: '+count+' layouts, grouped actions, confirmation, subscription ID, status ownership, UID lookup, late result and secret reveal');
} finally {
 await browser?.close();
 await new Promise(resolve=>server.close(resolve));
}
