// Created by Василий Маслов on 29.10.2026.
import assert from 'node:assert/strict';
import {readFile,mkdir} from 'node:fs/promises';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';
const require=createRequire(import.meta.url),{chromium}=require(process.env.MIMIC_PLAYWRIGHT_MODULE??'playwright');
const html=await readFile('../Sources/MimicMCP/Resources/panel.html','utf8');
for(const style of ['regular','bold']){
 const font=await readFile(`../Sources/Mimic/Resources/mimic-win95-${style}.ttf`);
 assert(html.includes(`data:font/ttf;base64,${font.toString('base64')}`),`${style} bytes must match native resources`);
}
assert(!html.includes("local('MS Sans Serif 95"));
const server=createServer((_,reply)=>{reply.setHeader('Content-Type','text/html');reply.end(html);});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const output=process.env.MIMIC_RETRO_FONT_OUTPUT??'/private/tmp/MimicRetroFonts-20261029';
await mkdir(output,{recursive:true});
let browser;
try{
 browser=await chromium.launch({headless:true,executablePath:process.env.MIMIC_CHROME_EXECUTABLE});
 const page=await browser.newPage({viewport:{width:520,height:1050}}),errors=[],external=[];
 page.on('pageerror',error=>errors.push(error.message));
 await page.route('**/*',route=>{const url=route.request().url();if(url.startsWith(`http://127.0.0.1:${server.address().port}/`)||url.startsWith('data:'))return route.continue();external.push(url);return route.abort();});
 const url=`http://127.0.0.1:${server.address().port}/?preview=1`;
 await page.goto(url);await page.waitForFunction(()=>!!window.mimicToolsFixture);
 await page.locator('.chrome-icon-gear').locator('..').click();
 await page.locator('[data-setup=appearance]').click();
 const win95=page.locator('[data-appearance-choice=windows95]');
 await win95.click();
 await page.waitForFunction(()=>document.documentElement.dataset.appearance==='windows95');
 await page.waitForFunction(()=>!document.querySelector('[data-appearance-choice=windows95]').disabled);
 assert.equal(await win95.getAttribute('aria-checked'),'true');
 assert.equal(await page.locator('.appearance-message').innerText(),'');
 const loaded=await page.evaluate(async()=>{
  const result=[];
  for(const weight of [400,700]){
   const faces=await document.fonts.load(`${weight} 11px "Mimic Win95"`,'Проверка Ёё Windows 95');
   result.push(faces.map(face=>({family:face.family,weight:face.weight,status:face.status})));
  }
  return result;
 });
 for(let i=0;i<2;i++){assert.equal(loaded[i].length,1);assert.equal(loaded[i][0].weight,String(i?700:400));assert.equal(loaded[i][0].status,'loaded');}
 await page.keyboard.press('Escape');
 for(const width of [360,520])for(const scheme of ['light','dark']){
  await page.setViewportSize({width,height:1050});await page.emulateMedia({colorScheme:scheme});
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),`${width}/${scheme} overflow`);
  await page.screenshot({path:`${output}/win95-${scheme}-${width}.png`,fullPage:true});
 }
 // Switching away/back and a fresh document must not depend on a local font cache.
 await page.evaluate(()=>window.mimicToolsFixture.appearance('tileGrid'));
 await page.evaluate(()=>window.mimicToolsFixture.appearance('windows95'));
 await page.reload();await page.waitForFunction(()=>!!window.mimicToolsFixture);
 assert.equal((await page.evaluate(()=>document.fonts.load('bold 11px "Mimic Win95"','Ёё'))).length,1);
 assert.deepEqual(external,[]);assert.deepEqual(errors,[]);
 console.log('PASS: real Win95 picker; identical native/web font bytes; Regular/Bold load offline; Russian text; narrow/light/dark; fresh document.');
}finally{await browser?.close();server.close();}
