//
//  check-simulator-access.mjs
//  MimicPanel
//
//  Created by Василий Маслов on 29.10.2026.
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {build} from 'esbuild';

const result=await build({entryPoints:[new URL('./simulator.ts',import.meta.url).pathname],bundle:true,write:false,format:'cjs',platform:'browser',external:['./simulator-input','./simulator-keyboard','./simulator-video']});
const context=vm.createContext({module:{exports:{}},require:()=>({}),Error,document:{hidden:false},performance,setTimeout,clearTimeout,crypto});
vm.runInContext(result.outputFiles[0].text,context);
const {SimulatorPanel}=context.module.exports;
function panel(config={workspaceSelected:true,workspaceAuthorized:false}){
 const p=Object.create(SimulatorPanel.prototype);
 const node=()=>{
  const attributes=new Map();
  return{textContent:'',style:{},dataset:{},hidden:false,parentElement:{hidden:false},classList:{toggle(){}},matches:()=>false,
   getAttribute:name=>attributes.get(name)??null,setAttribute:(name,value)=>attributes.set(name,value),removeAttribute:name=>attributes.delete(name)};
 };
 Object.assign(p,{generation:0,loading:false,acting:false,disposed:false,selectingDevice:false,attached:false,session:null,config:null,phase:'idle',selectedDeviceID:null,viewerID:'viewer',geometry:0,message:node(),inputNotice:node(),status:node(),workspace:node(),connectButton:node(),workspaceButton:node(),cancelWorkspaceButton:node(),connectionActions:node(),helperNotice:node(),helperDetails:node(),host:{dataset:{}},surface:node(),body:node(),picker:{open:false},get:()=>({context:{checkoutId:'/fixture'},simulator:{visible:true},blocked:false}),update(){},renderChoices(){},stopDelivery(){},pollWorkspace:async()=>{},externalSimulatorBusy:()=>false,call:async()=>({...config,devices:[{id:'device',state:'Booted'}]})});
 p.expanded=false;
 return p;
}
for(const config of [
 {workspaceSelected:true,workspaceAuthorized:false},
 {workspaceAuthorized:true},
 {workspaceSelected:false,workspaceAuthorized:false,authorizationPending:false,authorizationState:'notRequested'},
 {workspaceSelected:false,workspaceAuthorized:false,authorizationPending:true,authorizationState:'selectingWorkspace'},
 {workspaceSelected:false,workspaceAuthorized:false,authorizationState:'workspaceSelectionRequested'},
]){
 const p=panel(config);let connects=0;p.connect=async()=>connects++;
 await p.load();assert.equal(connects,0);assert.equal(p.selectedDeviceID,'device');
 assert.equal(p.phase,p.pickerPending(config)?'workspaceSelection':(config.workspaceSelected??config.workspaceAuthorized)?'ready':'needsWorkspace');
 p.renderConnection();assert(!p.status.textContent.includes('Подключение…'));assert.equal(p.connectButton.hidden,p.phase!=='ready');
}
// Returning an old discovery result cannot restore the previous checkout selection.
{
 const p=panel();let complete;p.call=()=>new Promise(resolve=>complete=resolve);const pending=p.load();p.generation++;p.config=null;
 complete({workspaceSelected:true,devices:[{id:'old',state:'Booted'}]});await pending;assert.equal(p.config,null);assert.equal(p.selectedDeviceID,null);
}
// A double press admits one attach; a late reply after invalidation cannot own the new view.
{
 const p=panel();p.config={workspaceSelected:true,devices:[{id:'device',state:'Booted'}]};p.selectedDeviceID='device';let calls=0,complete;
 p.call=async()=>{calls++;return await new Promise(resolve=>complete=resolve);};
 const first=p.connectSelected();await p.connectSelected();assert.equal(calls,1);p.generation++;p.loading=false;complete({activity:null});await first;assert.equal(p.attached,false);assert.equal(p.session,null);
}
// A click can arrive during preloading. It shares discovery and cannot attach after collapse.
for(const visible of [true,false]){
 const p=panel(),connected=[];let release,discoveries=0;
 p.visible=true;p.call=()=>{discoveries++;return new Promise(resolve=>release=resolve);};
 p.connect=async device=>connected.push(device);
 const discovery=p.load(),opening=p.openViewer();p.visible=visible;
 release({workspaceSelected:true,devices:[{id:'device',state:'Booted'}]});
 await Promise.all([discovery,opening]);assert.equal(discoveries,1);
 assert.deepEqual(connected,visible?['device']:[]);
}
// Device choices never call attach; explicit selection is persisted through the native owner.
{
 const p=panel();p.config={viewerSelectionVersion:1,workspaceSelected:true,devices:[{id:'device',state:'Booted'}]};const operations=[];p.call=async op=>{operations.push(op);return p.config;};
 await p.selectDevice('device');assert.deepEqual(operations,['simulator_ui_select_device']);assert.equal(p.selectedDeviceID,'device');assert.equal(p.attached,false);
}
// Lease loss is shown for manual recovery and never replays attach or user input.
{
 const p=panel();Object.assign(p,{attached:true,loading:true,heartbeatChain:Promise.resolve(),phase:'authorize'});let renewals=0;
 p.call=async()=>{renewals++;return{session:null};};
 await p.heartbeat();assert.equal(renewals,1);assert.equal(p.attached,true);assert.equal(p.phase,'authorize');assert.equal(p.message.textContent,'');
}
{
 const p=panel();let reconnects=0;p.connect=async()=>reconnects++;p.disconnect=async()=>{p.session=null;};await p.recoverPassive('noSession');assert.equal(reconnects,0);assert.equal(p.phase,'error');
}
// A failed HID gesture belongs to the old session; manual reconnect must be usable.
{
 const p=panel(),node=()=>({textContent:'',hidden:false});
 Object.assign(p,{hidFailure:'arguments',inputNotice:{textContent:'old input failure'},image:node(),canvas:node(),title:node(),detail:node()});p.host.dataset.hidFailure='arguments';
 await p.disconnect();assert.equal(p.hidFailure,'');assert.equal(p.inputNotice.textContent,'');assert.equal(p.host.dataset.hidFailure,undefined);
}
const helperBundle=await build({entryPoints:[new URL('./simulator-connection.ts',import.meta.url).pathname],bundle:true,write:false,format:'esm',platform:'node'});
const {helperHealth,preferredDevice}=await import('data:text/javascript;base64,'+Buffer.from(helperBundle.outputFiles[0].text).toString('base64'));
assert.equal(helperHealth({helperFreshness:'outdated',compatibility:'compatible'}),'outdated');
assert.equal(helperHealth({helperFreshness:'current',compatibility:'incompatible'}),'incompatible');
assert.equal(helperHealth({native:{version:'1',build:'2'},helper:{version:'1',build:'1'}}),'outdated');
assert.equal(helperHealth({helperFreshness:'current',compatibility:'compatible'}),'current');assert.equal(helperHealth(null),'unknown');
assert.equal(preferredDevice([{id:'device',state:'Booted'}],'missing'),'missing');
assert.equal(preferredDevice([{id:'one',state:'Booted'},{id:'two',state:'Booted'}]),null);
console.log('PASS: explicit connect, old native compatibility, truthful picker status, stale discovery/attach, duplicate press, persisted device selection, manual recovery and helper health');
