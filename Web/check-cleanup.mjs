// Created by Василий Маслов on 15.11.2026.
import assert from 'node:assert/strict';
import {mkdir} from 'node:fs/promises';
import {createRequire} from 'node:module';

const require=createRequire(import.meta.url);
const {chromium}=require(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const url=new URL('../Sources/MimicMCP/Resources/panel.html?preview=1',import.meta.url);
const output='/private/tmp/mimic-cleanup-web';
await mkdir(output,{recursive:true});
const browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});

try{
 const page=await browser.newPage({viewport:{width:520,height:830}});
 const errors=[];
 page.on('pageerror',error=>errors.push(error.message));
 await page.goto(url.href);
 await page.waitForFunction(()=>!!window.mimicCleanupFixture);
 const layout=side=>page.evaluate(side=>window.mimicDragFixture.set({
  version:1,revision:0,rows:[{id:'cleanup-row',slots:side===0?['cleanup',null]:[null,'cleanup']},{id:'neighbour',slots:['builds']}]
 }),side);
 const card=page.locator('[data-block=cleanup]');
 const mode=value=>card.locator('.cleanup-'+value+'[data-visible]');
 const launch=id=>card.locator('[data-cleanup-tool='+id+']');
 const state=value=>page.evaluate(value=>window.mimicCleanupFixture.update(value),value);

 for(const appearance of ['tileGrid','windows95','windowsXP']){
  await page.evaluate(value=>window.mimicToolsFixture.appearance(value),appearance);
  for(const scheme of appearance==='tileGrid'?['light','dark']:['light']){
   await page.emulateMedia({colorScheme:scheme});
   for(const scale of [1,2])for(const width of [320,520])for(const side of [0,1]){
    await page.setViewportSize({width,height:830});
    await page.evaluate(scale=>document.documentElement.style.fontSize=13*scale+'px',scale);
    await layout(side);
    await page.waitForFunction(scale=>Number(document.documentElement.style.getPropertyValue('--bootstrap-text-scale'))===scale,scale);
    const g=await card.evaluate(node=>{
     const parent=node.parentElement,grid=parent.getBoundingClientRect(),box=node.getBoundingClientRect();
     return {width:box.width,height:box.height,left:box.left-grid.left,
      expected:(grid.width-parseFloat(getComputedStyle(parent).columnGap))/2,
      fits:[...node.querySelectorAll('.cleanup-ready button')].every(b=>b.scrollWidth<=b.clientWidth+1&&b.getBoundingClientRect().bottom<=box.bottom),
      heights:[...node.querySelectorAll('.cleanup-ready button')].map(b=>b.offsetHeight)};
    });
    assert(Math.abs(g.width-g.expected)<1,JSON.stringify({appearance,width,scale,side,g}));
    assert(Math.abs(g.height-160*scale)<1,JSON.stringify({appearance,width,scale,g}));
    assert(side===0?g.left<1:g.left>g.width);
    assert(g.fits,JSON.stringify({appearance,width,scale,g}));
    if(appearance==='tileGrid')assert(g.heights.every(h=>h>=44*scale));
    assert(await card.locator('.retro-caption').isHidden());
    if(width===320&&side===0)await card.screenshot({path:output+'/'+appearance+'-'+scheme+'-'+scale+'.png'});
   }
  }
 }

 await page.evaluate(()=>{window.mimicToolsFixture.appearance('tileGrid');document.documentElement.style.fontSize='13px';});
 await layout(0);
 await page.waitForFunction(()=>document.documentElement.style.getPropertyValue('--bootstrap-text-scale')==='1');
 const geometry=locator=>locator.evaluate(node=>[node.offsetLeft,node.offsetTop,node.offsetWidth,node.offsetHeight]);
 const before=await geometry(card);
 const peer=page.locator('[data-block=builds]'),peerBefore=await geometry(peer);
 await launch('derivedDataCleanup').press('Enter');
 await mode('active').waitFor();
 const [task]=await page.evaluate(()=>window.mimicCleanupFixture.tasks());
 assert.equal(task.toolID,'derivedDataCleanup');
 assert(await launch('fullCleanup').isHidden());
 await state({busyElsewhere:false,active:{id:task.id,toolID:task.toolID,phase:'blocked',canCancel:true}});
 assert.equal(await card.locator('.cleanup-phase').textContent(),'Xcode не закрыт');
 await state({busyElsewhere:false,active:{id:task.id,toolID:task.toolID,phase:'running',canCancel:true,progress:{unit:'entries',completed:4,total:10}}});
 assert.deepEqual(await card.locator('progress').evaluate(n=>[n.value,n.max]),[4,10]);
 await card.screenshot({path:output+'/active.png'});
 await card.getByRole('button',{name:'Отменить',exact:true}).click();
 await mode('result').waitFor();
 assert.match(await mode('result').innerText(),/Отменено/);
 await page.waitForTimeout(3000);
 assert(await mode('result').isVisible());
 await mode('ready').waitFor({timeout:1600});
 assert.deepEqual(await geometry(card),before);
 assert.deepEqual(await geometry(peer),peerBefore);

 await launch('fullCleanup').click();
 await mode('active').waitFor();
 const [full]=await page.evaluate(()=>window.mimicCleanupFixture.tasks());
 assert.equal(full.toolID,'fullCleanup');
 await state({busyElsewhere:true});
 await mode('elsewhere').waitFor();
 assert(await card.locator('.cleanup-cancel').isHidden());
 await page.emulateMedia({reducedMotion:'reduce'});
 await state({busyElsewhere:false,result:{id:full.id,toolID:full.toolID,status:'failed',finishedAtMS:Date.now()}});
 await mode('result').waitFor();
 assert.match(await mode('result').innerText(),/Ошибка/);
 await mode('ready').waitFor({timeout:4600});
 assert.equal(await card.locator('.cleanup-ready').evaluate(node=>getComputedStyle(node).transitionDuration),'0s');
 await state({busyElsewhere:false,result:{id:'old-result',toolID:full.toolID,status:'succeeded',finishedAtMS:Date.now()-12000}});
 assert(await mode('ready').isVisible());
 assert.deepEqual(errors,[]);
}finally{await browser.close();}
