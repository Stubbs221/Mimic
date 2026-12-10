// Created by Василий Маслов on 29.10.2026.
import assert from 'node:assert/strict';
import {readFile,readdir} from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';

const web=path.dirname(fileURLToPath(import.meta.url));
// A copied source fixture can exercise diagnostics without touching the user's checkout.
const root=process.argv[2]?path.resolve(process.argv[2]):path.dirname(web);
const read=p=>readFile(path.join(root,p),'utf8');
const tokens=JSON.parse(await read('Sources/MimicCore/Resources/panel-design-tokens.json'));
const failures=[];
function fail(file,text,offset,message){const line=text.slice(0,offset).split('\n').length;failures.push(`${file}:${line}: ${message}`);}
const keys=Object.keys(tokens.palettes.light).sort();
for(const [mode,palette]of Object.entries({...tokens.palettes,...tokens.retroPalettes})){
 try{assert.deepEqual(Object.keys(palette).sort(),keys);}catch{failures.push(`panel-design-tokens.json: ${mode}: incomplete semantic palette`);}
 for(const [role,value]of Object.entries(palette))if(!/^#[0-9a-f]{6}$/i.test(value))failures.push(`panel-design-tokens.json: ${mode}/${role}: invalid color`);
}
assert.equal(tokens.metrics.collapsedHeight,160,'all collapsed cards share one baseline height');
assert.deepEqual(tokens.library.modes,['bLight','bDark','windows95','windowsXP']);
const known=new Set([...keys,...Object.keys(tokens.metrics),...Object.keys(tokens.states)]);
// Fixed artwork masks are injected by build.mjs from assets/chrome.
const chromeMaskReferences=new Set(['icon-plus','icon-history','icon-gear','icon-branch','icon-chevron','icon-usage-flame','icon-usage-sparkles']);
for(const file of ['Web/panel.css','Web/ui-kit.css']){
 const text=await read(file);
 for(const m of text.matchAll(/var\(--mimic-([A-Za-z][A-Za-z0-9-]*)(?=[,)])/g))if(!known.has(m[1])&&!(file==='Web/panel.css'&&chromeMaskReferences.has(m[1])))fail(file,text,m.index,`unknown token ${m[1]}`);
 for(const m of text.matchAll(/\[data-appearance=["']?legacy/g))fail(file,text,m.index,'removed appearance renderer');
 const paletteValues=new Set(Object.values(tokens.palettes).flatMap(p=>Object.values(p).map(c=>c.toLowerCase())));
 for(const m of text.matchAll(/#[0-9a-fA-F]{6}(?![0-9a-fA-F])/g))if(paletteValues.has(m[0].toLowerCase()))fail(file,text,m.index,'use the shared semantic color token');
}
for(const name of await readdir(path.join(root,'Sources/Mimic'))){
 if(!name.endsWith('.swift'))continue;const file='Sources/Mimic/'+name,text=await read(file);
 for(const m of text.matchAll(/(?:theme|self\.theme)\.color\("([^"\n]+)"\)/g))fail(file,text,m.index,`use typed color role .${m[1]}`);
 for(const m of text.matchAll(/\.foregroundStyle\(\.(?:red|green|orange|indigo|purple|blue)\)/g))fail(file,text,m.index,'use mimicForeground with a semantic status role');
 for(const m of text.matchAll(/PanelAppearance\.legacy|theme\.tiled/g))fail(file,text,m.index,'removed appearance branch');
 for(const m of text.matchAll(/(?:theme|self\.theme)\.color\(\.([A-Za-z]+)\)/g))if(!known.has(m[1]))fail(file,text,m.index,`unknown color role ${m[1]}`);
}
const appearance=await read('Web/appearance.ts');
if(/type CodexAppearance[^;]*['"]legacy['"]/.test(appearance))failures.push('Web/appearance.ts: removed appearance in selectable type');
const core=await read('Sources/MimicCore/PanelDesignSystem.swift');
const declaredColors=new Set((core.match(/enum PanelColorRole[^]*?case ([^]*?)\n}/)?.[1]??'').split(/[,\s]+/));
for(const role of keys)if(!declaredColors.has(role))failures.push('PanelDesignSystem.swift: missing role '+role);
const declaredMetrics=new Set((core.match(/enum PanelMetric[^]*?case ([^]*?)\n}/)?.[1]??'').split(/[,\s]+/));
for(const role of Object.keys(tokens.metrics))if(!declaredMetrics.has(role))failures.push('PanelDesignSystem.swift: missing metric '+role);
for(const role of declaredMetrics)if(role&&!Object.hasOwn(tokens.metrics,role))failures.push('panel-design-tokens.json: missing metric '+role);
// The checked-in snapshot is local and deterministic; normal UI checks never require live Figma access.
const contractCheck=spawnSync(process.env.PYTHON||'python3',[
 path.resolve(web,'../scripts/check-design-contract.py'),
 '--root',root,'--contract',path.join(root,'DesignSystem/contract.json'),'--coverage',path.join(root,'DesignSystem/surfaces.json')
],{encoding:'utf8',timeout:30000,maxBuffer:4*1024*1024});
if(contractCheck.error)failures.push('scripts/check-design-contract.py: could not run Python3: '+contractCheck.error.message);
else if(contractCheck.status!==0)failures.push((contractCheck.stdout+contractCheck.stderr).trim()||'scripts/check-design-contract.py: exported contract check failed');
else if(contractCheck.stdout.trim())console.log(contractCheck.stdout.trim());
if(failures.length){console.error(failures.join('\n'));process.exitCode=1;}else console.log(`PASS: four modes, ${keys.length} semantic colors, shared geometry, typed native roles and no legacy renderer`);
