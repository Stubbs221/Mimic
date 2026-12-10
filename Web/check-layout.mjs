// Created by Василий Маслов on 06.10.2026.
import assert from 'node:assert/strict';
import {build} from 'esbuild';
async function compiled(path){const result=await build({entryPoints:[new URL(path,import.meta.url).pathname],bundle:true,write:false,format:'esm',platform:'node'});return import('data:text/javascript;base64,'+Buffer.from(result.outputFiles[0].text).toString('base64'));}
const {standard,change,insert,validate,compact,DragPreview}=await compiled('./layout.ts');
const {DragGesture,DropGeometry,scrollSpeed}=await compiled('./drag-gesture.ts');
const row=slots=>({id:crypto.randomUUID(),slots});
let rows=[row(['utils','builds']),row(['ci','simulators']),row([null,'format'])],layout={version:1,revision:0,rows};
let next=change(layout,l=>insert(l,'utils',{row:rows[1].id,slot:1}));
assert.deepEqual(next.rows.map(r=>r.slots),[['builds','ci'],['simulators','utils'],[null,'format']]);
next=change(next,l=>insert(l,'utils',{row:rows[0].id,slot:0}));assert.deepEqual(next.rows,rows);
next=change(next,l=>insert(l,'builds',{row:rows[2].id,slot:0}));assert.deepEqual(next.rows.map(r=>r.slots),[['utils',null],['ci','simulators'],['builds','format']]);
rows=[row(['utils','format']),row(['bootstrap']),row(['ci','builds']),row(['simulators',null]),row(['beta'])];layout={version:1,revision:0,rows};
next=change(layout,l=>insert(l,'utils',{row:rows[2].id,slot:0}));assert.deepEqual(next.rows.map(r=>r.slots),[[null,'format'],['bootstrap'],['utils','ci'],['builds','simulators'],['beta']]);
layout={version:1,revision:0,rows:[...rows.slice(0,3),rows[4]]};next=change(layout,l=>insert(l,'utils',{row:rows[2].id,slot:1}));assert.deepEqual(next.rows.map(r=>r.slots),[[null,'format'],['bootstrap'],['ci','utils'],['builds',null],['beta']]);
const before=structuredClone(layout);assert.throws(()=>insert(layout,'bootstrap',{row:rows[2].id,slot:0}));assert.deepEqual(layout,before);
const original=standard(),blocks=original.rows.flatMap(r=>r.slots).filter(Boolean);
for(const block of blocks)for(const target of [{},...original.rows.flatMap(r=>[{before:r.id},...(r.slots.length===2&&original.rows.find(r=>r.slots.includes(block)).slots.length===2?[{row:r.id,slot:0},{row:r.id,slot:1}]:[])])]){
 const value=change(original,l=>insert(l,block,target));validate(value);assert.deepEqual(value.rows.flatMap(r=>r.slots).filter(Boolean).sort(),[...blocks].sort());for(const kind of blocks)assert.equal(value.rows.find(r=>r.slots.includes(kind)).slots.length,original.rows.find(r=>r.slots.includes(kind)).slots.length);
}
const gesture=new DragGesture();
gesture.press({x:0,y:0});
assert(!gesture.move({x:3,y:0}));
assert.equal(gesture.phase,'waiting');
assert(gesture.move({x:40,y:1}),'the first large movement lifts immediately');
assert(!gesture.move({x:50,y:0}),'activation happens once');
assert.equal(gesture.phase,'dragging');
assert.equal(scrollSpeed(24,600),-200);assert.equal(scrollSpeed(576,600),200);assert.equal(scrollSpeed(300,600),0);assert.equal(scrollSpeed(650,600),400);
console.log('PASS: insertion parity scenarios, sizes/identities/no loss, atomic rejection, movement threshold/click distinction, bounded scrolling');

// Size changes remain atomic and use the same session IDs on repeated previews.
const origin=standard(),ids=[crypto.randomUUID(),crypto.randomUUID(),crypto.randomUUID()];
next=change(origin,l=>insert(l,'bootstrap',{before:origin.rows[1].id},'mini',1,ids));assert.deepEqual(next.rows[0].slots,[null,'bootstrap']);
const enlarged=change(origin,l=>insert(l,'builds',{before:origin.rows[1].id},'full',undefined,ids));assert.deepEqual(enlarged.rows[1].slots,['builds']);assert.deepEqual(enlarged.rows[2].slots,['utils',null]);
assert.deepEqual(enlarged,change(origin,l=>insert(l,'builds',{before:origin.rows[1].id},'full',undefined,ids)));
next=change(origin,l=>insert(l,'bootstrap',{row:origin.rows[1].id,slot:1},'mini',undefined,ids));assert.deepEqual(next.rows[0].slots,['utils','bootstrap']);assert.equal(next.rows[0].id,origin.rows[1].id);assert.deepEqual(next.rows.flatMap(r=>r.slots).filter(Boolean).sort(),origin.rows.flatMap(r=>r.slots).filter(Boolean).sort());
const rejected=structuredClone(origin);assert.throws(()=>insert(rejected,'bootstrap',{row:origin.rows[1].id,slot:0},'full'));assert.deepEqual(rejected,origin);

const geometry=new DropGeometry(origin.rows,[
 {row:origin.rows[0].id,slot:0,x:0,y:0,width:328,height:160},
 {row:origin.rows[1].id,slot:0,x:0,y:172,width:328,height:160},
 {row:origin.rows[1].id,slot:1,x:0,y:344,width:328,height:160}
],328);
const gap={before:origin.rows[1].id};
assert.deepEqual(geometry.drop({x:164,y:166},'mini',false),{target:gap,size:'full',miniSlot:undefined});
assert.deepEqual(geometry.drop({x:315,y:166},'full',false),{target:gap,size:'mini',miniSlot:1});
assert.deepEqual(geometry.drop({x:164,y:166},'mini',true),{target:gap,size:'mini',miniSlot:1});
assert.deepEqual(geometry.drop({x:300,y:240},'full',false),{target:{row:origin.rows[1].id,slot:0},size:'mini'});
assert.deepEqual(geometry.drop({x:20,y:420},'full',false),{target:{row:origin.rows[1].id,slot:1},size:'mini'});
assert.equal(geometry.drop({x:329,y:420},'full',false),null);
rows=[row([null,'utils']),row(['bootstrap']),row(['builds',null]),row(['ci','simulators'])];layout={version:1,revision:0,rows};
compact(layout,'simulators');assert.deepEqual(layout.rows.map(r=>r.slots),[['utils','builds'],['bootstrap'],['ci',null],[null,'simulators']]);
compact(layout);assert.deepEqual(layout.rows.map(r=>r.slots),[['utils','builds'],['bootstrap'],['ci','simulators']]);
const preview=new DragPreview(origin,'bootstrap'),target={before:origin.rows[1].id};
assert(preview.propose(target,'mini',1));const shown=structuredClone(preview.preview);
assert(preview.propose(target,'mini',0));assert(preview.propose(target,'mini',1));assert.deepEqual(preview.preview,shown);
assert(!preview.propose({row:crypto.randomUUID(),slot:0},'mini'));assert(!preview.valid);assert.deepEqual(preview.preview,shown);
assert(preview.propose(target,'full'));assert.deepEqual(preview.preview,origin);
console.log('PASS: size and exact side from drop geometry, standalone compaction, deterministic preview IDs, invalid feedback/no loss');
