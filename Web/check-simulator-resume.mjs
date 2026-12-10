//
//  check-simulator-resume.mjs
//  MimicPanel
//
//  Created by Василий Маслов on 07.10.2026.
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import vm from 'node:vm';
import {transform} from 'esbuild';

// Exercise the real visibility/heartbeat methods with deferred native acknowledgements.
const code=(await transform(await readFile(new URL('./simulator.ts',import.meta.url),'utf8'),{loader:'ts',format:'cjs',target:'es2022'})).code;
const helperModule={exports:{}};vm.runInNewContext((await transform(await readFile(new URL('./simulator-connection.ts',import.meta.url),'utf8'),{loader:'ts',format:'cjs'})).code,{module:helperModule});
const document={hidden:false};
const modules={
 './simulator-connection':helperModule.exports,
 './panel-visibility':{panelIsHidden:()=>document.hidden},
 './ui-kit':{setTooltip:(node,text)=>{node.dataset.mimicTooltip=text;}}
};
const context=vm.createContext({module:{exports:{}},require:name=>modules[name]??{},document,setTimeout,clearTimeout,TextEncoder,Error,performance});
vm.runInContext(code,context);
const {SimulatorPanel}=context.module.exports;
const flush=async()=>{for(let n=0;n<20;n++)await Promise.resolve();};
function fixture(videoAccess={mode:'video'}){
 const heartbeats=[],captures=[],transports=[];let nativeVisible=true,attaches=0;
 const panel=Object.create(SimulatorPanel.prototype),node=()=>({textContent:'',hidden:false,disabled:false,parentElement:{hidden:false},classList:{toggle(){}},querySelector:()=>null,append(child){child.parentElement=this;}});
 Object.assign(panel,{choices:{querySelectorAll:()=>[]},config:null,selectedDeviceID:null,phase:'idle',workspace:node(),connectButton:node(),workspaceButton:node(),cancelWorkspaceButton:node(),helperNotice:node(),helperDetails:node(),connectionActions:node(),actions:node(),header:node(),menu:node()});
 Object.assign(panel,{viewerID:'viewer',touch:{geometry:null,ready:false,active:false},keyboardInput:{reset(){}},visible:true,attached:true,disposed:false,delivering:false,deliveryEpoch:0,generation:0,geometry:0,capturing:false,session:{id:'session',revision:1},heartbeatChain:Promise.resolve(),keyboard:{value:''},host:{dataset:{}},message:{dataset:{}},get:()=>({simulator:{visible:true}}),update(){},fit(){},syncSourceControls(){},prepareTouch:async()=>{},setExpanded(){},stopDelivery(){this.deliveryEpoch++;this.delivering=false;},capture:async()=>{assert.equal(nativeVisible,true,'Capture must wait until native visibility is acknowledged');captures.push('fresh');},player:{attach:async(_access,transport,poll)=>{attaches++;transports.push(transport);assert.equal(typeof poll,'function','Default MCP delivery must have a private packet reader');}},tool:async(_name,args)=>{
  if(args.operation==='simulator_ui_viewer_heartbeat')return new Promise(resolve=>heartbeats.push({visible:args.visible,release(){nativeVisible=args.visible;resolve({session:{id:'session',revision:1}});}}));
  assert.equal(args.operation,'simulator_ui_video');return videoAccess;
 }});
 return {panel,heartbeats,captures,transports,attaches:()=>attaches};
}
{
 const f=fixture();f.panel.setVisible(false);await flush();assert.equal(f.heartbeats.length,1);assert.equal(f.heartbeats[0].visible,false);
 f.panel.setVisible(true);await flush();assert.equal(f.captures.length,0);assert.equal(f.heartbeats.length,1,'Visibility heartbeats must not overtake each other');
 f.heartbeats[0].release();await flush();assert.equal(f.heartbeats.length,2);assert.equal(f.heartbeats[1].visible,true);assert.equal(f.captures.length,0);
 f.heartbeats[1].release();await flush();assert.equal(f.captures.length,1);assert.equal(f.attaches(),1);assert.deepEqual(f.transports,['mcp']);
}
{
 const f=fixture({mode:'video',url:'ws://127.0.0.1:1234',token:'fixture',openCodeSocket:true});
 const failures=[];
 Object.assign(f.panel,{visible:false,imageSource:'auto',fallback:reason=>failures.push(reason)});
 f.panel.setVisible(true);await flush();f.heartbeats[0].release();await flush();
 assert.deepEqual(f.transports,['websocket']);
 f.panel.videoFailed('videoDisconnected');await flush();
 assert.deepEqual(f.transports,['websocket','mcp']);assert.deepEqual(failures,[]);
 f.panel.videoFailed('videoDisconnected');assert.deepEqual(failures,['videoDisconnected']);
}
{
 const f=fixture();f.panel.visible=false;f.panel.setVisible(true);await flush();assert.equal(f.heartbeats.length,1);
 f.panel.setVisible(false);await flush();f.heartbeats[0].release();await flush();
 assert.equal(f.captures.length,0,'A collapsed generation must not fetch or attach video after a late heartbeat');assert.equal(f.attaches(),0);
 assert.equal(f.heartbeats[1].visible,false);f.heartbeats[1].release();await flush();
 f.panel.setVisible(true);await flush();f.heartbeats[2].release();await flush();assert.equal(f.captures.length,1);assert.equal(f.attaches(),1);
}
{
 const f=fixture();f.panel.visible=false;f.panel.setVisible(true);await flush();f.panel.disposed=true;f.panel.stopDelivery();f.heartbeats[0].release();await flush();
 assert.equal(f.captures.length,0);assert.equal(f.attaches(),0);
}
// Exercise passive capture failures while the viewer has remained visible.
for(const reason of ['connectionLost','noSession','invalidResponse']){
 const f=fixture(),connections=[];
 Object.assign(f.panel,{session:{id:'session',deviceID:'selected-device',revision:1},recoveredCapture:false,loading:false,acting:false,benchmarking:false,get:()=>({simulator:{visible:true,busy:false}}),tool:async()=>{throw Object.assign(new Error('lost'),{code:reason});},disconnect:async function(){this.generation++;this.deliveryEpoch++;this.attached=false;this.session=null;},connect:async function(device,recovery){connections.push({device,recovery});this.recoveredCapture=recovery;this.attached=true;this.session={id:'replacement',deviceID:device,revision:1};}});
 await SimulatorPanel.prototype.capture.call(f.panel);
 assert.deepEqual(connections,[]);assert.equal(f.panel.phase,'error');
 await SimulatorPanel.prototype.capture.call(f.panel);
 assert.equal(connections.length,0,'A permanently unavailable device must await explicit reconnection');
 assert.equal(f.panel.message.dataset.mimicTooltip,reason);
}
{
 const f=fixture();let rejectRead,reconnects=0;
 Object.assign(f.panel,{session:{id:'session',deviceID:'selected-device',revision:1},loading:false,acting:false,get:()=>({simulator:{visible:true,busy:false}}),tool:()=>new Promise((_,reject)=>{rejectRead=reject;}),connect:async()=>{reconnects++;}});
 const read=SimulatorPanel.prototype.capture.call(f.panel);await flush();
 f.panel.setVisible(false);rejectRead(Object.assign(new Error('lost'),{code:'connectionLost'}));await read;
 assert.equal(reconnects,0,'A late hidden read must not reattach a viewer');
}
// Heartbeat failures unrelated to a visibility change still expose manual recovery.
for(const reason of ['connectionLost','noSession','invalidResponse']){
 const f=fixture(),connections=[];
 Object.assign(f.panel,{session:{id:'session',deviceID:'selected-device',revision:1},recoveredCapture:false,loading:false,acting:false,benchmarking:false,tool:async()=>{throw Object.assign(new Error('expired'),{code:reason});},disconnect:async function(){this.generation++;this.deliveryEpoch++;this.attached=false;this.session=null;},connect:async function(device,recovery){connections.push({device,recovery});this.recoveredCapture=recovery;this.attached=true;this.session={id:'replacement',deviceID:device,revision:1};}});
 await f.panel.heartbeat();await flush();
 assert.deepEqual(connections,[]);assert.equal(f.panel.phase,'error');
 await f.panel.heartbeat();await flush();assert.equal(connections.length,0,'Expired heartbeat must await explicit reconnection');
 assert.equal(f.panel.host.dataset.connectionLostCode,reason);
}
{
 const f=fixture();let reconnects=0;
 Object.assign(f.panel,{visible:false,session:{id:'session',deviceID:'selected-device',revision:1},tool:async()=>{throw Object.assign(new Error('expired'),{code:'noSession'});},connect:async()=>{reconnects++;}});
 await f.panel.heartbeat();await flush();assert.equal(reconnects,0);assert.equal(f.panel.session.deviceID,'selected-device','Hidden expiry must retain the selection for visible recovery');
}
{
 const f=fixture(),connections=[];
 Object.assign(f.panel,{visible:false,resumeAfterHide:true,session:{id:'session',deviceID:'original-device',revision:1},
  config:{devices:[{id:'original-device',state:'Booted'},{id:'other-device',state:'Booted'}],selectedDeviceID:'other-device',workspaceSelected:true},
  tool:async()=>{throw Object.assign(new Error('expired'),{code:'noSession'});},
  disconnect:async function(){this.generation++;this.stopDelivery();this.attached=false;this.session=null;},
  connect:async function(deviceID){connections.push(deviceID);this.attached=true;this.session={id:'replacement',deviceID,revision:1};}});
 f.panel.setVisible(true);await flush();
 assert.deepEqual(connections,['original-device'],'Returning reattaches the same iPhone even if another device was selected elsewhere');
 await f.panel.heartbeat();await flush();
 assert.deepEqual(connections,['original-device'],'An expired viewer gets one automatic reattach after returning');
 assert.equal(f.panel.phase,'error');
}
{
 const f=fixture();let rejectHeartbeat,reconnects=0;
 Object.assign(f.panel,{session:{id:'session',deviceID:'selected-device',revision:1},tool:()=>new Promise((_,reject)=>{rejectHeartbeat=reject;}),connect:async()=>{reconnects++;}});
 const pending=f.panel.heartbeat();await flush();f.panel.disposed=true;rejectHeartbeat(Object.assign(new Error('expired'),{code:'noSession'}));await pending;await flush();assert.equal(reconnects,0);
}
// A queued attach must survive the former 180-poll cutoff and report its actual stage.
{
 const f=fixture(),stages=[];let polls=0;
 context.setTimeout=callback=>{queueMicrotask(callback);return 0;};
 Object.assign(f.panel,{config:{devices:[{id:'selected-device',state:'Booted'}]},update(){stages.push([this.phase,this.queueBlocked]);},tool:async()=>{polls++;return {activity:{id:'attach',deviceID:'selected-device',status:polls<=200?'queued':polls===201?'preparing':polls===202?'running':'succeeded',connectionStep:polls===201?'authorize':polls===202?'startSession':null},state:{activities:polls===1?[{id:'old-command',status:'unknown',queueReleased:false}]:[]}};}});
 await f.panel.wait('attach',0,true);
 assert.equal(polls,203,'Queue waiting must not time out and return to the picker');
 assert.deepEqual(stages[0],['queued',true]);assert.deepEqual(stages[1],['queued',false]);
 assert.deepEqual(stages.slice(-2),[['authorize',false],['startSession',false]]);
 f.panel.tool=async()=>{f.panel.generation++;return {activity:{status:'succeeded'}};};
 await assert.rejects(f.panel.wait('attach',0,true),/sim.v2.changed/);
 f.panel.generation=0;f.panel.tool=async()=>({activity:{status:'unknown'}});
 await assert.rejects(f.panel.wait('attach',0,true),/sim.v2.unknown/);
 context.setTimeout=setTimeout;
}
// Render the real status logic: a disconnected panel has no stream metrics or unrelated busy label.
{
 const f=fixture(),node=()=>({setAttribute(){},hidden:false,textContent:'',style:{},dataset:{}});
 Object.assign(f.panel,{loading:true,phase:'queued',acting:false,frame:null,session:null,mode:'connecting',home:node(),rotate:node(),expand:node(),disconnectButton:node(),notice:{...node(),dataset:{}},title:node(),detail:node(),surface:node(),keyboard:node(),status:node(),viewport:node(),picker:node(),selector:node(),metrics:node(),get:()=>({simulator:{busy:true}}),syncCardTitle(){},blocked:()=>true,showMetrics(){},renderMenu(){},fit(){}});
 SimulatorPanel.prototype.update.call(f.panel);
 assert.equal(f.panel.status.textContent,'sim.connection.queued');assert.equal(f.panel.metrics.hidden,true);
 f.panel.loading=false;f.panel.phase='idle';SimulatorPanel.prototype.update.call(f.panel);
 assert.equal(f.panel.status.textContent,'sim.connection.idle');
}
{
 const f=fixture(),node=()=>({setAttribute(){},hidden:false,textContent:'',style:{},dataset:{}});let reads=0,busy=true;
 Object.assign(f.panel,{loading:false,acting:false,frame:null,session:{id:'session',deviceID:'selected-device',revision:2,ready:true},mode:'video',delivering:true,home:node(),rotate:node(),expand:node(),disconnectButton:node(),notice:{...node(),dataset:{}},title:node(),detail:node(),surface:node(),keyboard:node(),status:node(),viewport:node(),picker:node(),selector:node(),metrics:node(),get:()=>({simulator:{busy}}),syncCardTitle(){},blocked:()=>false,showMetrics(){},renderMenu(){},fit(){},videoLabel:()=> 'video',capture:async()=>{reads++;}});
 SimulatorPanel.prototype.update.call(f.panel);assert.equal(reads,0);
 busy=false;SimulatorPanel.prototype.update.call(f.panel);assert.equal(reads,1,'A video viewer must recover its post-command observation after native becomes idle');
 f.panel.delivering=false;SimulatorPanel.prototype.update.call(f.panel);assert.equal(reads,1,'Stopped delivery must not fetch a new observation');
}
console.log('PASS: ordered visibility acknowledgement, fresh MCP resume, lifecycle guards, manual recovery after session loss, deferred command observation, long queue waiting and connection status');
