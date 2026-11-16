// Created by Василий Маслов on 29.10.2026.
import assert from 'node:assert/strict';
import {build} from 'esbuild';
async function compiled(file){const result=await build({entryPoints:[new URL(file,import.meta.url).pathname],bundle:true,write:false,format:'esm',platform:'node'});return import('data:text/javascript;base64,'+Buffer.from(result.outputFiles[0].text).toString('base64'));}
const {AppearanceState,resolveAppearance,appearances}=await compiled('./appearance.ts');
assert.deepEqual(appearances,['tileGrid','windows95','windowsXP']);
assert.equal(resolveAppearance('legacy'),'tileGrid');assert.equal(resolveAppearance('invalid','windowsXP'),'windowsXP');
const state=new AppearanceState();
assert.equal(state.accept({version:1,selection:'legacy',revision:7},undefined),'tileGrid');
assert.equal(state.accept({version:1,selection:'windowsXP',revision:8},undefined),'windowsXP');
assert.equal(state.accept({version:1,selection:'legacy',revision:7},undefined),'windowsXP');
assert.equal(state.accept({version:1,selection:'invalid',revision:9},undefined),'windowsXP');
assert.equal(state.accept({version:1,selection:'tileGrid',revision:8},undefined),'windowsXP');
const {color,metric}=await compiled('./ui-kit.ts');
assert.equal(metric('collapsedHeight'),160);
for(const mode of ['windows95','windowsXP'])for(const role of ['paper','ink','accent','error'])assert.equal(color(role,mode,true),color(role,mode,false));
assert.notEqual(color('paper','tileGrid',false),color('paper','tileGrid',true));
console.log('PASS: removed-theme migration, stale/equal revision isolation, unknown values, four skin adapters and shared geometry');
