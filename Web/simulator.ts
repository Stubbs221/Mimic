import {panelIsHidden} from './panel-visibility';
import {button,classifiedElement as el,setTooltip} from './ui-kit';
// Created by Василий Маслов on 07.10.2026.
import ru from './ru.json';
import {helperHealth,phaseKey,preferredDevice,type ConnectionPhase,type SimulatorDelivery} from './simulator-connection';
const t=(key:string)=>(ru as Record<string,string>)[key]??key;
import {SimulatorContinuousInput,type TouchAccess} from './simulator-input';
import {SimulatorKeyboardInput} from './simulator-keyboard';
import {SimulatorVideoPlayer,probeSecureVideoSocket,type VideoAccess,type VideoMetrics} from './simulator-video';
export type SimulatorContext={checkoutId:string;branch:string;sha:string;xcode:string;appleTarget:unknown;profileID:string|null;profileRevision:string|null};
export type SimulatorSession={id:string;deviceID:string;context:SimulatorContext;revision:number|null;ready:boolean};
export type SimulatorActivity={id:string;kind:string;status:string;errorCode?:string;deviceID?:string;queueReleased:boolean;connectionStep?:string};
export type SimulatorState={session:SimulatorSession|null;activities:SimulatorActivity[];busy:boolean;visible?:boolean;protocolVersion?:number;version?:string;inputOwner?:string|null};
export type Frame={sessionID:string;revision:number;width:number;height:number;image:string;mimeType:string;targets?:unknown[]};
type Device={id:string;name:string;runtime:string;state:string;deviceTypeIdentifier?:string};
type DeviceProfile={model:string;width?:number;height?:number;radii?:number[];chromeIdentifier?:string;maskIdentifier?:string};
type Config={deviceProfiles?:Record<string,DeviceProfile>;capabilities?:{keys:string[]};context:SimulatorContext;version:string;visible:boolean;workspaceAuthorized:boolean;workspaceSelected?:boolean;authorizationState?:string;devices:Device[];recentIDs?:string[];authorizationPending?:boolean;workspaceName?:string|null;workspaceSource?:string|null;workspaceIssue?:string|null;selectedDeviceID?:string|null;viewerSelectionVersion?:number};
type Tool=(name:string,args?:Record<string,unknown>)=>Promise<any>;
type Snapshot={context:SimulatorContext|null;simulator?:SimulatorState;blocked:boolean;delivery?:SimulatorDelivery;lifecycle?:{instanceID?:string}};
type ConnectionFailure={action:'devices'|'workspace'|'chooseDevice'|'connect'};
const phoneFrames=new Map([
 ['com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro','iphone-17-pro'],
 ['com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro','iphone-18-pro'],
]);
// Both models have a 71.9 × 150 mm body and a 1206 × 2622 display at 460 ppi.
const phoneFrameScale={width:71.9/(1206*25.4/460),height:150/(2622*25.4/460)};
/** Split by Unicode scalars, never in the middle of a UTF-8 sequence or surrogate pair. */
export function textChunks(value:string,limit=8192){const chunks:string[]=[];let chunk='',size=0;const encoder=new TextEncoder();for(const scalar of value){const bytes=encoder.encode(scalar).length;if(size+bytes>limit){chunks.push(chunk);chunk='';size=0;}chunk+=scalar;size+=bytes;}if(chunk)chunks.push(chunk);return chunks;}
/** Known families receive a bezel only; the captured image supplies real cutouts. Unknown identifiers stay neutral. */
export function deviceBody(identifier:string){const model=identifier.split('.').at(-1)??'';if(/^iPhone-(?:X(?:R|S|s)?|1[1-8](?:-|$)|Air(?:-|$))/.test(model))return 'iphone';if(/^iPhone-(?:SE|[5-8])/.test(model))return 'iphone-classic';if(/^iPad(?:-|Pro|Air|Mini|mini)/.test(model)&&/[0-9]|generation|inch/i.test(model))return 'ipad';return 'neutral';}
/** Each instance owns a viewer; DOM, focus and selection survive ordinary state polling. */
export class SimulatorPanel {
 readonly viewerID=crypto.randomUUID();
 private config:Config|null=null;private contextKey='';private xcodeKey='';private session:SimulatorSession|null=null;private frame:Frame|null=null;
 private visible=false;private attached=false;private attaching=false;private loading=false;private acting=false;private generation=0;private geometry=0;private disposed=false;
 private detachPending:Promise<void>|null=null;
 private imageSource:'auto'|'mcp'|'websocket'|'snapshots'='auto';private inputSource:'hid'|'apple'='hid';private inputSuspended=false;
 private sourceControls=el('div','sim-sources');private sourceButtons:HTMLButtonElement[]=[];private touch:SimulatorContinuousInput;private switchingSource=false;private hidFailure='';private videoSocketURL:string|null=null;
 private openCodeSocket=false;private automaticSocketFallback:VideoAccess|null=null;
 private mode:'connecting'|'video'|'snapshots'='connecting';private delivering=false;private deliveryEpoch=0;private snapshotTimer:ReturnType<typeof setTimeout>|null=null;
 private heartbeatTimer:ReturnType<typeof setInterval>;private composing=false;private keyboardSending=false;private keyboardInput:SimulatorKeyboardInput;
 private heartbeatChain:Promise<void>=Promise.resolve();
 private phase:ConnectionPhase='idle';private selectedDeviceID:string|null=null;private lifecycleID:string|undefined;private pickerPolling:Promise<void>|null=null;private resetPending:Promise<void>|null=null;private deviceLoad:Promise<void>|null=null;private selectingDevice=false;
 private revealFrame=false;
 private workspace=el('p','sim-workspace');private connectionActions=el('div','sim-connection-actions');private connectButton=el('button','primary sim-connect',t('sim.connection.connectButton'));private workspaceButton=el('button','quiet sim-workspace-choose',t('sim.connection.changeWorkspace'));private cancelWorkspaceButton=el('button','quiet',t('sim.connection.cancelWorkspace'));private helperNotice=el('div','sim-helper-notice');private helperDetails=el('details','sim-helper-details');
 private restoreDevice:string|null|undefined;private resumeAfterHide=false;
 private connectionFailure:ConnectionFailure|null=null;private queueBlocked=false;private commandError:string|null=null;
 private orientation='portrait';private expanded=false;private isolated:HTMLElement[]=[];
 private frameVisible=true;
 private inputNotice=el('p','sim-input-notice');private metrics=el('div','sim-metrics');private detail=el('span','sim-detail');private profile:DeviceProfile|undefined;private masks:Record<string,string>|null=null;private resizeObserver:ResizeObserver;private benchmarking=false;private benchmarkFailure='';private lastVideoMetrics:VideoMetrics|null=null;private videoDiagnostics=el('pre','sim-video-diagnostics');private videoSizeKey='';private snapshotCount=0;private snapshotStart=0;private snapshotLatencies:number[]=[];
 private cardTitle:HTMLButtonElement|null=null;private cardAnchor:Comment|null=null;
 private secureProbe:AbortController|null=null;
 private title=el('strong','sim-name',t('sim.v2.title'));private status=el('span','sim-state');private message=el('p','sim-message');
 private picker=el('details','sim-picker');private selector=el('button','sim-switch',t('sim.v2.choose'));private search=el('input','sim-search');private choices=el('div','sim-choices');
 private header=el('div','sim-header');private actions=el('div','sim-actions');
 private menu=el('details','sim-menu');private menuList=el('div','sim-menu-list');
 private heading=el('strong','sim-heading',t('sim.v2.title'));
 private notice=el('p','sim-notice');private diagnostics=el('details','sim-diagnostics');private diagnosticActions=el('div','sim-diagnostic-actions');
 private menuChecks:(()=>void)[]=[];
 private viewport=el('div','sim-viewport');private body=el('div','sim-device neutral');private surface=el('div','sim-surface');
 private phoneFrame=el('div','sim-phone-frame');
 private image=el('img','simulator-image');private canvas=el('canvas','simulator-video');private keyboard=el('input','sim-keyboard');
 private home:HTMLButtonElement;private rotate:HTMLButtonElement;private expand:HTMLButtonElement;private player:SimulatorVideoPlayer;
 private drag:{pointer:number;x:number;y:number;time:number;geometry:number;revision:number;rect:DOMRect}|null=null;
 private wheel:{x:number;y:number;dx:number;dy:number;geometry:number;revision:number;at:number}|null=null;private wheelTimer:ReturnType<typeof setTimeout>|null=null;
 private wheelCommand=false;private manualActivityID:string|null=null;private manualActivities=new Set<string>();
 constructor(readonly host:HTMLElement,private tool:Tool,private get:()=>Snapshot,private refresh:()=>Promise<void>,private readonly developerControls=false,private viewerChanged?:(deviceID:string|null)=>void,private selectionChanged?:()=>void,private connectionChanged?:()=>void){
  host.classList.add('simulator-v2');
  this.touch=new SimulatorContinuousInput(this.viewerID,(op,args)=>this.call(op,args),error=>{if(error)this.useFallbackInput(error,'connectionLost');this.update();},geometry=>void this.touchEnded(geometry));
  this.keyboardInput=new SimulatorKeyboardInput(async action=>{
   const generation=this.generation;
   this.keyboardSending=true;
   try{return await this.command(action,true);}
   finally{if(generation===this.generation)this.keyboardSending=false;}
  },()=>{if(this.visible&&!panelIsHidden()&&!this.disposed){void this.refresh();void this.capture(false);}});
  if(this.developerControls)this.buildSourceControls();
  const identity=el('div','sim-identity');this.header.append(this.heading,this.menu);identity.append(this.selector);
  this.connectButton.type='button';this.connectButton.onclick=()=>void this.performConnectionAction();this.workspaceButton.type='button';this.workspaceButton.onclick=()=>void this.authorize();this.cancelWorkspaceButton.type='button';this.cancelWorkspaceButton.onclick=()=>void this.cancelWorkspace();this.connectionActions.append(this.connectButton,this.workspaceButton,this.cancelWorkspaceButton);
  const help=el('summary','',t('sim.connection.reconnectHelp'));this.helperDetails.append(help,el('p','',this.reconnectInstructions));this.helperNotice.setAttribute('role','status');
  this.status.setAttribute('role','status');this.message.setAttribute('role','status');
  this.search.type='search';this.search.placeholder=t('sim.v2.searchPlaceholder');this.search.setAttribute('aria-label',t('sim.v2.search'));this.search.oninput=()=>this.renderChoices();
  this.picker.id='sim-picker-'+this.viewerID;this.selector.type='button';this.selector.setAttribute('aria-controls',this.picker.id);this.selector.replaceChildren(this.title,el('span','sim-chevron','⌄'));this.picker.ontoggle=()=>{this.selector.setAttribute('aria-expanded',String(this.picker.open));if(this.picker.open&&!this.config&&this.phase!=='error')void this.load();this.fit();};
  this.home=button('Home',()=>void this.command({type:'home'}),false,'quiet');
  this.rotate=button(t('sim.v2.rotateLabel'),()=>void this.command({type:'orientation',orientation:this.orientation==='portrait'?'landscapeLeft':'portrait'}),false,'quiet');
  setTooltip(this.rotate, t('sim.v2.rotate'));
  this.expand=button(t('sim.v2.expand'),()=>this.setExpanded(!this.expanded),false,'quiet');
  this.expand.setAttribute('aria-pressed','false');
  const menuTitle=el('summary','sim-more','…');setTooltip(menuTitle, t('sim.v2.menu'));menuTitle.setAttribute('aria-label',t('sim.v2.menu'));this.menu.append(menuTitle);
  // The disclosure follows the toolbar in document flow, below the interactive screen.
  this.menuList.id='sim-menu-'+this.viewerID;this.menuList.hidden=true;menuTitle.setAttribute('aria-controls',this.menuList.id);this.menu.ontoggle=()=>{this.menuList.hidden=!this.menu.open;if(this.menu.open){this.picker.open=false;this.renderMenu();}};
  this.actions.setAttribute('role','group');this.actions.setAttribute('aria-label',t('sim.v2.menu'));
  this.actions.append(this.home,this.rotate,this.expand);this.selector.onclick=()=>{this.menu.open=false;this.picker.open=!this.picker.open;};const disclosure=el('summary');disclosure.hidden=true;this.picker.append(disclosure,this.search,this.choices);
  this.notice.setAttribute('role','status');
  this.surface.tabIndex=0;this.surface.setAttribute('role','application');this.surface.setAttribute('aria-label',t('sim.v2.screen'));setTooltip(this.surface, t('sim.v2.screen'));
  this.image.alt=t('sim.v2.screenImage');this.image.draggable=false;this.image.hidden=true;this.canvas.hidden=true;this.canvas.setAttribute('aria-hidden','true');
  this.keyboard.type='text';this.keyboard.autocomplete='off';this.keyboard.spellcheck=false;this.keyboard.setAttribute('aria-label',t('sim.v2.input'));this.keyboard.tabIndex=-1;
  this.phoneFrame.setAttribute('aria-hidden','true');
  for(const control of ['action','volume-up','volume-down','side','camera'])this.phoneFrame.append(el('span',`sim-phone-control ${control}`));
  this.surface.append(this.image,this.canvas,this.keyboard);this.body.append(this.phoneFrame,this.surface);this.viewport.append(this.body);this.inputNotice.setAttribute('role','status');
  const feedback=el('div','sim-connection-feedback');feedback.append(this.status,this.workspace,this.message,this.connectionActions);
  const helper=el('div','sim-helper-feedback');helper.append(this.helperNotice,this.helperDetails);
  host.append(this.header,identity,feedback,helper,this.picker,this.notice,this.inputNotice,this.viewport,this.actions,this.menuList);
  if(this.developerControls){
   this.viewport.before(this.sourceControls);
   this.videoDiagnostics.hidden=true;
   this.diagnostics.append(el('summary','',t('sim.v4.diagnostics')),this.detail,this.metrics,this.diagnosticActions,this.videoDiagnostics);
   this.diagnostics.ontoggle=()=>{this.fit();if(this.diagnostics.open)this.diagnosticActions.scrollIntoView({block:'nearest',inline:'nearest'});};
   host.append(this.diagnostics);
  }
  this.player=new SimulatorVideoPlayer(this.canvas,reason=>this.videoFailed(reason),metrics=>{this.lastVideoMetrics=metrics;this.canvas.dataset.metrics=JSON.stringify(metrics);if(this.developerControls)this.showMetrics(metrics);},()=>{if(this.mode==='video')return;this.mode='video';this.phase='viewing';this.canvas.hidden=false;this.image.hidden=true;this.message.textContent=this.commandError??'';this.update();});
  this.surface.onfocus=()=>{if(!this.blocked())this.keyboard.focus({preventScroll:true});};
  this.bindInput();this.resizeObserver=new ResizeObserver(()=>this.fit());this.resizeObserver.observe(this.viewport);
  window.addEventListener('focus',this.focusInput);window.addEventListener('blur',this.blurInput);document.addEventListener('visibilitychange',this.visibilityChanged);window.addEventListener('keydown',this.escape,true);window.addEventListener('resize',this.resized);
  this.heartbeatTimer=setInterval(()=>void this.heartbeat(),10000);this.renderMenu();this.update();
 }
 /** Move the existing collapse control into the retained simulator header. */
 setCardHeader(title:HTMLButtonElement|null,_collapse:()=>void){if(title===this.cardTitle)return;if(this.cardTitle&&this.cardAnchor){this.cardAnchor.replaceWith(this.cardTitle);this.cardTitle.querySelector('.block-name')!.textContent=t('sim.v2.title');this.cardAnchor=null;}this.cardTitle=title;this.host.classList.toggle('simulator-expanded-view',!!title);this.heading.hidden=!!title;if(title){this.cardAnchor=document.createComment('simulator-header');title.replaceWith(this.cardAnchor);this.heading.before(title);this.syncCardTitle();}}

 // MARK: - Explicit image and input sources (approved Figma V2, 201:507)
 private buildSourceControls(){
  const image=el('div','sim-source-group'),input=el('div','sim-source-group');
  image.setAttribute('role','group');image.setAttribute('aria-label',t('sim.source.image'));input.setAttribute('role','group');input.setAttribute('aria-label',t('sim.source.input'));
  image.append(el('span','sim-source-label',t('sim.source.image')));input.append(el('span','sim-source-label',t('sim.source.input')));
  const images=el('div','sim-source-image-options'),inputs=el('div','sim-source-input-options');
  for(const [value,key] of [['auto','sim.source.auto'],['mcp','sim.source.mcp'],['websocket','sim.source.websocket'],['snapshots','sim.source.snapshots']] as const){const b=el('button','sim-source-option',t(key));b.type='button';b.dataset.imageSource=value;b.onclick=()=>void this.changeSource(value,this.inputSource);images.append(b);this.sourceButtons.push(b);}
  for(const [value,key] of [['hid','sim.source.hid'],['apple','sim.source.apple']] as const){const b=el('button','sim-source-option',t(key));b.type='button';b.dataset.inputSource=value;b.onclick=()=>void this.changeSource(this.imageSource,value);setTooltip(b, t(value==='hid'?'sim.source.hidHint':'sim.source.appleHint'));inputs.append(b);this.sourceButtons.push(b);}
  image.append(images);input.append(inputs);this.sourceControls.append(image,input);
 }
 private syncSourceControls(){
  this.sourceControls.hidden=!this.session;this.host.dataset.imageSource=this.imageSource;this.host.dataset.inputSource=this.inputSource;this.host.dataset.hidActive=String(this.touch?.active??false);this.host.dataset.hidReady=String(this.touch?.ready??false);
  for(const b of this.sourceButtons){const selected=b.dataset.imageSource?b.dataset.imageSource===this.imageSource:b.dataset.inputSource===this.inputSource;b.setAttribute('aria-pressed',String(selected));b.disabled=this.loading||this.switchingSource||this.acting||this.benchmarking;}
  const socket=this.sourceButtons.find(b=>b.dataset.imageSource==='websocket');if(socket&&!this.socketAllowed(this.videoSocketURL??undefined)){socket.disabled=true;setTooltip(socket, t('sim.source.socketUnavailable'));}
  if(this.inputSource==='hid'&&this.hidFailure)this.inputNotice.textContent=this.hidFailure;
 }
 private socketAllowed(url?:string){
  if(!url)return false;
  if(this.openCodeSocket&&this.videoSocketURL===url)return true;
  let domains:unknown;try{domains=JSON.parse(this.host.dataset.hostConnectDomains??'[]');}catch{return false;}
  return Array.isArray(domains)&&domains.some(d=>typeof d==='string'&&(url?d===new URL(url).origin:/^wss?:\/\//.test(d)));
 }
 private async changeSource(image:typeof this.imageSource,input:typeof this.inputSource){
  if(this.switchingSource||image===this.imageSource&&input===this.inputSource)return;
  this.switchingSource=true;this.update();
  try{await this.touch.cancel();this.hidFailure='';this.inputNotice.textContent='';
   if(image===this.imageSource){this.inputSource=input;this.switchingSource=false;await this.heartbeat();await this.capture();await this.prepareTouch();return;}
   this.stopDelivery();this.imageSource=image;this.inputSource=input;delete this.host.dataset.sourceFailure;await this.call('simulator_ui_video_stop',{viewerID:this.viewerID});this.switchingSource=false;await this.resume();}
  catch(error){this.message.textContent=this.error(error);}finally{this.switchingSource=false;this.update();}
 }
 private touchPreparation:Promise<void>|null=null;
 private prepareTouch(){if(this.touchPreparation)return this.touchPreparation;const preparing=this.prepareTouchOnce();this.touchPreparation=preparing;void preparing.finally(()=>{if(this.touchPreparation===preparing)this.touchPreparation=null;});return preparing;}
 private async prepareTouchOnce(){
  if(this.inputSource!=='hid'||!this.session||!this.frame&&!this.touch.geometry||!this.visible||panelIsHidden()||this.disposed||this.hidFailure||this.touch.active||this.inputSuspended||this.acting||this.switchingSource||this.loading||this.get().blocked||this.externalSimulatorBusy())return;
  if(this.touch.ready&&this.touch.matches(this.session.id,(this.frame??this.touch.geometry!).width,(this.frame??this.touch.geometry!).height,this.orientation))return;
  const generation=this.generation;
  try{if(this.touch.ready)await this.touch.cancel();await this.touch.prepare();if(generation!==this.generation)return;this.hidFailure='';delete this.host.dataset.hidFailure;}catch(error){if(generation!==this.generation||(error as {code?:string})?.code==='occupied')return;this.useFallbackInput(error,'unavailable');}this.update();
 }
 /** Future gestures can use Apple input if HID fails. A gesture already sent is never replayed. */
 private useFallbackInput(error:unknown,fallbackCode:string){
  if(this.developerControls)this.hidFailure=t('sim.source.hidUnavailable');
  else this.inputSource='apple';
  this.host.dataset.hidFailure=String((error as {code?:string})?.code??fallbackCode);
 }
 private async touchEnded(geometry?:TouchAccess){
  this.hidPointerEnding=false;
  if(geometry&&geometry.sessionID===this.session?.id&&Number.isSafeInteger(geometry.revision)){
   this.session={...this.session,revision:geometry.revision!,ready:false};this.frame=null;
   // H.264 supplies the visible image. Apple observations are refreshed on demand,
   // so a passive screenshot cannot reserve the FIFO between successive gestures.
   if(this.mode==='snapshots')void this.capture();this.update();return;
  }
  this.frame=null;await this.heartbeat();await this.refresh();await this.capture();await this.prepareTouch();if(this.visible&&!panelIsHidden())this.update();
 }
 private syncCardTitle(){const name=this.cardTitle?.querySelector('.block-name');if(name)name.textContent=t('sim.v2.title');}
 private call(operation:string,args:Record<string,unknown>={}){return this.tool('simulator_ui_observe',{operation,...args});}
 private visibilityChanged=()=>{if(panelIsHidden()){this.pauseViewer();}else if(this.visible)void this.resume();else void this.heartbeat();};
 private pauseViewer(){if(this.session)this.resumeAfterHide=true;this.stopDelivery();void this.heartbeat();}
 private resized=()=>this.fit();
 private escape=(event:KeyboardEvent)=>{if(event.key!=='Escape'||!this.visible)return;if(this.menu.open||this.picker.open){event.preventDefault();event.stopImmediatePropagation();if(this.menu.open){this.closeMenu();}else if(this.session){this.picker.open=false;this.selector.focus();}else{this.search.blur();this.cardTitle?.focus();}return;}if(this.expanded){event.preventDefault();event.stopImmediatePropagation();this.setExpanded(false);}};
 setVisible(value:boolean){value=value&&this.get().simulator?.visible===true;if(value===this.visible)return;this.visible=value;if(value)void this.resume();else{this.revealFrame=false;this.setExpanded(false);this.pauseViewer();this.keyboardInput.reset();this.keyboard.value='';}this.update();}
 invalidate(){
  const key=JSON.stringify(this.get().context),instance=this.get().lifecycle?.instanceID;
  if(key===this.contextKey&&instance===this.lifecycleID)return;
  this.contextKey=key;this.lifecycleID=instance;this.config=null;this.selectedDeviceID=null;this.deviceLoad=null;this.restoreDevice=undefined;this.resumeAfterHide=false;
  // Invalidate every pending stage, including discovery and picker polling.
  const reset=this.disconnect();this.resetPending=reset;void reset.finally(()=>{if(this.resetPending!==reset)return;this.resetPending=null;if(!this.disposed&&this.visible)void this.load();});
 }
 /** Compact and Expanded controls share a single viewer and recovery state. */
 compactState(){
  const devices=this.config?.devices.map(d=>({id:d.id,label:this.model(d)+' · '+d.runtime}))??[];
  const action=this.connectionFailure?.action??(this.config&&!devices.length?'devices':'connect');
  const choosingWorkspace=this.phase==='workspaceSelection';
  const workspaceAction=choosingWorkspace||action==='workspace'||action==='connect'&&!!this.config&&!(this.config.workspaceSelected??this.config.workspaceAuthorized);
  return{devices,action,workspaceAction,choosingWorkspace,phase:this.phase,selectedDeviceID:this.selectedDeviceID,connected:!!this.session,
   blocked:this.acting||this.loading||!!this.resetPending||this.selectingDevice||this.benchmarking||this.get().blocked||this.externalSimulatorBusy(),
   status:this.status.textContent??'',
   helper:helperHealth(this.get().delivery)};
 }
 get reconnectInstructions(){return t(this.host.dataset.openCode==='true'?'sim.connection.reconnectOpenCode':'sim.connection.reconnectInstructions');}
 async performConnectionAction(){
  const {action}=this.compactState();
  if(action==='devices')await this.load();
  else if(action==='workspace')await this.authorize();
  else if(action==='chooseDevice'){this.picker.open=true;this.search.focus({preventScroll:true});}
  else await this.openViewer();
 }
 selectCompactDevice(deviceID:string){return this.selectDevice(deviceID,this.visible&&!!this.session);}
 disconnectViewer(){this.restoreDevice=undefined;this.resumeAfterHide=false;this.viewerChanged?.(null);return this.disconnect();}
 /** Restore an existing chat view after the host recreates its panel. Null migrates a legacy expanded card. */
 restoreViewer(deviceID:string|null){this.restoreDevice=deviceID;}
 preferredBuildDevice(){return this.session?.deviceID??this.restoreDevice??this.selectedDeviceID??null;}
 /** Open a retained viewer or connect to the saved device on an explicit card action. */
 async openViewer(){
  if(!this.visible||panelIsHidden()||this.disposed)return;
  const generation=this.generation;
  if(this.resetPending)await this.resetPending;
  if(!this.config)await this.load();
  if(generation!==this.generation||!this.visible||panelIsHidden()||this.disposed)return;
  this.restoreDevice=undefined;
  this.revealFrame=true;
  if(this.session){this.revealScreenIfReady();return;}
  if(this.config)await this.connectSelected();
 }
 async connectSelected(){
  const generation=this.generation;
  if(this.resetPending)await this.resetPending;
  if(!this.config)await this.load();
  if(generation!==this.generation||!this.config||this.loading||this.selectingDevice||this.acting||this.disposed||this.get().blocked||this.externalSimulatorBusy()||helperHealth(this.get().delivery)==='incompatible')return;
  const device=this.config.devices.find(d=>d.id.toLowerCase()===this.selectedDeviceID?.toLowerCase());
  if(!device){if(this.config.devices.length)this.message.textContent=t('sim.connection.selectDevice');this.picker.open=true;this.search.focus({preventScroll:true});return;}
  if(this.session?.deviceID.toLowerCase()===device.id.toLowerCase())return;
  if(!(this.config.workspaceSelected??this.config.workspaceAuthorized)){
   if(this.phase==='workspaceSelection')return;
   await this.authorize();
   if(generation!==this.generation||!this.visible||panelIsHidden()||!(this.config?.workspaceSelected??this.config?.workspaceAuthorized)||this.selectedDeviceID?.toLowerCase()!==device.id.toLowerCase())return;
  }
  await this.connect(device.id);
 }
 private revealScreenIfReady(){
  if(!this.revealFrame||!this.visible||panelIsHidden()||!this.frame&&this.player.firstPaintAt===null)return;
  this.revealFrame=false;
  this.viewport.scrollIntoView({block:'nearest',inline:'nearest'});
 }
 prepareSelection(){if(!this.config&&!this.loading&&!this.disposed&&this.phase!=='error')void this.load();}
 chooseWorkspace(){return this.authorize();}
 cancelWorkspaceSelection(){return this.cancelWorkspace();}
 summary(){const d=this.config?.devices.find(d=>d.id===this.selectedDeviceID);return d?this.model(d):t('sim.v2.select');}
 private renderConnection(){
  if(this.session&&(this.frame||!this.visible&&this.session.ready))this.phase='viewing';
  const controls=this.compactState();
  const status=t(this.queueBlocked?'sim.v3.queueBlocked':this.phase==='error'&&controls.action!=='connect'?'sim.connection.error.'+controls.action:
   this.config&&!controls.devices.length&&!this.loading&&this.phase!=='error'?'sim.connection.noDevices':phaseKey(this.phase));
  const label=this.session&&(this.frame||this.mode==='video')&&this.developerControls?status+' · '+t(this.mode==='video'?'sim.v2.video':'sim.v4.frames'):status;
  if(this.status.textContent!==label)this.status.textContent=label;
  this.host.dataset.connectionPhase=this.phase;
  this.workspace.textContent=this.config?.workspaceName?this.config.workspaceName+' · '+t('sim.workspace.source.'+(this.config.workspaceSource??'saved')):'';
  this.workspace.hidden=!!this.session&&!this.developerControls;
  const issue=this.config?.workspaceIssue;if(issue)this.workspace.textContent=t('sim.workspace.issue.'+issue)+(this.config?.workspaceName?' · '+this.config.workspaceName:'');
  this.connectButton.hidden=controls.connected||controls.workspaceAction||controls.helper==='incompatible'||!this.config&&controls.phase!=='error'||this.loading;
  this.connectButton.textContent=t(controls.action==='devices'?'sim.v2.refreshDevices':controls.action==='chooseDevice'?'sim.v2.choose':'sim.connection.connectButton');
  this.connectButton.disabled=controls.blocked||controls.helper==='incompatible';
  this.workspaceButton.textContent=t(controls.choosingWorkspace?'sim.connection.showWorkspace':'sim.v2.chooseWorkspace');
  this.workspaceButton.hidden=controls.connected||!controls.workspaceAction||controls.helper==='incompatible';
  this.workspaceButton.disabled=controls.blocked;
  this.cancelWorkspaceButton.hidden=!controls.choosingWorkspace||!this.config?.viewerSelectionVersion;
  this.workspaceButton.classList.toggle('primary',!controls.choosingWorkspace);this.workspaceButton.classList.toggle('quiet',controls.choosingWorkspace);
  this.connectionActions.hidden=!!this.session;
  const health=controls.helper,show=health==='outdated'||health==='incompatible';this.helperNotice.parentElement!.hidden=!show;
  if(show){const d=this.get().delivery;this.helperNotice.textContent=t('sim.helper.'+health)+' · Mimic '+String(d?.native?.version??'—')+' ('+String(d?.native?.build??'—')+') · helper '+String(d?.helper?.version??'—')+' ('+String(d?.helper?.build??'—')+')';}
  this.connectionChanged?.();
 }

 update(){
  this.syncCardTitle();const state=this.get().simulator;
  if(this.lifecycleID&&this.get().lifecycle?.instanceID&&this.lifecycleID!==this.get().lifecycle?.instanceID){this.invalidate();return;}
  this.renderConnection();
  for(const choice of Array.from(this.choices.querySelectorAll<HTMLButtonElement>('[data-device]')))choice.disabled=this.loading||this.selectingDevice||this.acting;
  // Global metadata can describe another panel in the same chat. A viewer heartbeat owns this selection.
  if(state?.session&&state.session.deviceID===this.session?.deviceID&&state.session.id===this.session?.id&&Number(state.session.revision)>=Number(this.session.revision)){if(this.session?.revision!==state.session.revision){this.geometry++;this.drag=null;if(this.touch.active)void this.touch.cancel().catch(()=>{});}this.session={...state.session};}
  // Agent commands invalidate command observations, even while passive H.264 continues to arrive.
  if(this.frame&&this.frame.revision!==this.session?.revision&&!state?.busy&&!this.acting){this.geometry++;this.drag=null;this.frame=null;void this.capture(false);}
  // A post-command read can be deferred by another viewer's capture. H.264 does
  // not poll snapshots, so retry the missing observation when native becomes idle.
  if(!this.frame&&this.session&&this.mode==='video'&&this.delivering&&!state?.busy&&!this.loading&&!this.acting&&!this.benchmarking&&!(this.inputSource==='hid'&&this.touch.ready))void this.capture();
  if(this.frame&&!this.touch.ready&&!this.touch.active)void this.prepareTouch();
  const blocked=this.blocked();const pointerBlocked=this.blocked(this.inputSource!=='hid');for(const button of [this.home,this.rotate])button.disabled=pointerBlocked;this.expand.disabled=!this.session;
  this.surface.setAttribute('aria-disabled',String(pointerBlocked||this.inputSource==='hid'&&!this.touch.ready));this.surface.tabIndex=this.session?0:-1;
  this.keyboard.setAttribute('aria-disabled',String(!this.canAcceptKeyboard()));this.host.dataset.mode=this.mode;
  this.viewport.hidden=!this.session;this.actions.hidden=!this.session;this.host.dataset.connected=String(!!this.session);
  const menuParent=this.session?this.actions:this.header;
  if(this.menu.parentElement!==menuParent){
   const menuTrigger=this.menu.querySelector('summary');
   const focused=menuTrigger===document.activeElement;
   menuParent.append(this.menu);
   if(focused)menuTrigger?.focus({preventScroll:true});
  }
  if(!this.session&&!this.loading&&!this.menu.open&&this.phase!=='workspaceSelection'&&this.phase!=='needsWorkspace'&&this.phase!=='error')this.picker.open=true;
  this.selector.disabled=this.loading||this.acting||this.benchmarking;if(!this.session)this.title.textContent=this.summary();
  setTooltip(this.selector, this.session?`${this.title.textContent} · ${this.detail.textContent}`:this.title.textContent??t('sim.v2.choose'));
  this.selector.setAttribute('aria-label',t('sim.v2.choose'));
  const busy=!!this.session&&(this.externalSimulatorBusy()||this.get().blocked||this.benchmarking);this.notice.textContent=busy?t(this.benchmarking?'sim.v4.diagnosticBusy':'sim.v4.busy'):this.developerControls&&this.session&&this.mode==='snapshots'&&this.imageSource==='auto'?t('sim.v4.fallback'):'';this.notice.dataset.kind=busy?'busy':'fallback';this.message.hidden=this.message.textContent===t('sim.v2.videoUnavailable')&&!!this.frame;
  this.metrics.hidden=!this.session;if(this.developerControls&&this.mode!=='video')this.showMetrics();this.host.dataset.inputDelivery=JSON.stringify(this.touch.deliveryMetrics);this.syncSourceControls();this.renderMenu();this.fit();this.revealScreenIfReady();
  if(!this.session&&this.restoreDevice!==undefined&&this.config&&!this.loading&&!this.resetPending)void this.resume();
 }
 /** The shared queue includes this panel's own operation; it is not an agent lock. */
 ownsManualActivity(id:string){return this.manualActivityID?.toLowerCase()===id.toLowerCase()||this.manualActivities?.has(id.toLowerCase())===true;}
 private rememberManualActivity(id:string){
  if(!this.manualActivities)return;this.manualActivities.add(id.toLowerCase());
  // Polling can still show an earlier command as running during a long paste.
  // Keep those observed identities until the projection catches up.
  const observed=new Set(this.get().simulator?.activities?.filter(a=>['queued','preparing','running','unknown'].includes(a.status)).map(a=>a.id.toLowerCase()));
  for(const previous of this.manualActivities){if(this.manualActivities.size<=32)break;if(previous!==id.toLowerCase()&&!observed.has(previous))this.manualActivities.delete(previous);}
 }
 private externalSimulatorBusy(){const state=this.get().simulator;const foreign=state?.activities?.some(a=>!this.ownsManualActivity(a.id)&&(['queued','preparing','running'].includes(a.status)||a.status==='unknown'&&!a.queueReleased));if(foreign)return true;if(state?.inputOwner?.toLowerCase()===this.viewerID.toLowerCase()&&(this.touch.active||this.touch.ready))return false;return state?.busy===true&&!state.activities?.some(a=>this.ownsManualActivity(a.id));}
 private blocked(observation=true){const reason=!this.visible||panelIsHidden()?'hidden':!this.session?'noSession':(observation? !this.frame||!this.session.ready&&!this.touch.active : !this.touch.ready)?'observation':this.loading?'connecting':this.acting?'command':this.benchmarking?'diagnostic':this.switchingSource?'source':this.get().blocked||this.externalSimulatorBusy()?'busy':'';this.host.dataset.inputBlockedReason=reason;return !!reason;}
 private load(){
  if(this.deviceLoad)return this.deviceLoad;
  if(this.loading||this.disposed||this.get().simulator?.visible!==true)return Promise.resolve();
  const pending=this.loadDevices();
  this.deviceLoad=pending;
  void pending.finally(()=>{if(this.deviceLoad===pending)this.deviceLoad=null;});
  return pending;
 }
 private async loadDevices(){
  const context=this.get().context,generation=this.generation;this.loading=true;this.phase='loadingDevices';this.connectionFailure=null;this.message.textContent='';this.update();
  try{const config=await this.call('simulator_ui_devices',{context}) as Config;if(generation!==this.generation||this.disposed)return;this.config=config;this.selectedDeviceID??=preferredDevice(config.devices,config.selectedDeviceID);this.renderChoices();this.message.textContent=config.devices.length?'':t('sim.v2.noDevices');this.phase=this.pickerPending(config)?'workspaceSelection':(config.workspaceSelected??config.workspaceAuthorized)?'ready':'needsWorkspace';}
  catch(error){if(generation===this.generation)this.showConnectionFailure('devices',this.error(error));}
  finally{if(generation===this.generation){this.loading=false;this.update();this.selectionChanged?.();}}
  if(generation===this.generation&&this.config&&this.pickerPending(this.config))void this.pollWorkspace(generation);
 }
 private pickerPending(config:Config){return config.authorizationState==='selectingWorkspace'||config.authorizationState==='workspaceSelectionRequested';}
 /** The inline device list opens the chosen device. The compact dropdown saves its selection. */
 private async selectDevice(deviceID:string,open=false){
  if(this.loading||this.selectingDevice||this.acting)return;this.selectingDevice=true;const generation=this.generation;
  try{if(this.config?.viewerSelectionVersion){const config=await this.call('simulator_ui_select_device',{context:this.get().context,deviceID});if(generation!==this.generation)return;this.config=config;}
   if(generation!==this.generation)return;
   if(this.session&&this.session.deviceID.toLowerCase()!==deviceID.toLowerCase()){
    await this.disconnectViewer();if(generation+1!==this.generation)return;
   }
   this.selectedDeviceID=deviceID;this.picker.open=false;this.phase=(this.config?.workspaceSelected??this.config?.workspaceAuthorized)?'ready':'needsWorkspace';this.renderChoices();
   this.connectionFailure=null;this.message.textContent='';
   this.selectionChanged?.();
  }catch(error){if(generation===this.generation)this.showConnectionFailure('chooseDevice',this.error(error));return;}finally{this.selectingDevice=false;this.update();}
  if(open)await this.openViewer();
 }
 private renderChoices(){
  const query=this.search.value.trim().toLocaleLowerCase(),devices=this.config?.devices??[],recent=new Set(this.config?.recentIDs??[]);
  const selected=devices.filter(d=>query?`${this.model(d)} ${d.name} ${d.runtime} ${d.id}`.toLocaleLowerCase().includes(query):d.state==='Booted'||recent.has(d.id));
  this.choices.replaceChildren();
  const groups=query?[[t('sim.v3.results'),selected] as const]:[[t('sim.v3.running'),selected.filter(d=>d.state==='Booted')] as const,[t('sim.v3.recent'),selected.filter(d=>d.state!=='Booted')] as const];
  for(const [label,items] of groups){if(!items.length)continue;this.choices.append(el('h3','sim-group',label));for(const device of items){const button=el('button','sim-choice');button.type='button';button.dataset.device=device.id;const duplicate=devices.filter(d=>this.model(d)===this.model(device)&&d.name===device.name&&d.runtime===device.runtime).length>1;button.append(el('strong','',this.model(device)),el('span','',`${device.name} · ${device.runtime} · ${device.state==='Booted'?t('sim.v2.booted'):t('sim.v2.boot')}${duplicate?' · '+device.id:''}`));button.setAttribute('aria-pressed',String(device.id.toLowerCase()===this.selectedDeviceID?.toLowerCase()));button.disabled=this.loading||this.selectingDevice;button.onclick=()=>void this.selectDevice(device.id,true);this.choices.append(button);}}
  if(!selected.length)this.choices.append(el('p','muted',query?t('sim.v2.noMatches'):t('sim.v2.noRecent')));
 }
 private model(device:Device){return this.config?.deviceProfiles?.[device.deviceTypeIdentifier??'']?.model??device.deviceTypeIdentifier?.split('.').at(-1)?.replaceAll('-',' ')??t('sim.v2.device');}
 private async authorize(){
  if(this.loading||this.acting||this.disposed)return;const generation=this.generation;
  this.phase='workspaceSelection';this.connectionFailure=null;this.message.textContent='';this.update();
  try{const config=await this.call('simulator_ui_authorize',{context:this.get().context});if(generation!==this.generation||this.disposed)return;this.config=config;this.renderChoices();await this.pollWorkspace(generation);}
  catch(error){if(generation===this.generation){this.showConnectionFailure('workspace',this.error(error));this.update();}}
 }
 private pollWorkspace(generation:number){
  if(this.pickerPolling)return this.pickerPolling;
  const polling=(async()=>{
   try{while(!this.disposed&&generation===this.generation&&this.config&&(this.pickerPending(this.config)||this.config.authorizationPending)){
    await new Promise(resolve=>setTimeout(resolve,500));if(generation!==this.generation||this.disposed)return;
    const config=await this.call('simulator_ui_devices',{context:this.get().context});if(generation!==this.generation||this.disposed)return;this.config=config;this.update();
   }
   if(generation===this.generation&&!this.disposed){this.phase=(this.config?.workspaceSelected??this.config?.workspaceAuthorized)?'ready':'needsWorkspace';this.message.textContent='';this.renderChoices();this.update();}
   }catch(error){if(generation===this.generation){this.showConnectionFailure('workspace',this.error(error));this.update();}}
  })();this.pickerPolling=polling;void polling.finally(()=>{if(this.pickerPolling===polling)this.pickerPolling=null;});return polling;
 }
 private async cancelWorkspace(){
  const generation=this.generation;
  try{if(this.config?.viewerSelectionVersion){const config=await this.call('simulator_ui_cancel_authorize',{context:this.get().context});if(generation!==this.generation)return;this.config=config;this.phase=(config.workspaceSelected??config.workspaceAuthorized)?'ready':'needsWorkspace';this.message.textContent='';this.update();}}
  catch(error){if(generation===this.generation){this.message.textContent=this.error(error);this.update();}}
 }
 private async connect(deviceID:string){
  if(this.detachPending){
   const generation=this.generation;
   await this.detachPending;
   if(generation!==this.generation)return;
  }
  if(this.loading||this.selectingDevice||this.acting||this.disposed||helperHealth(this.get().delivery)==='incompatible')return;
  if(!this.developerControls)this.inputSource='hid';
  this.resumeAfterHide=false;this.commandError=null;this.hidFailure='';this.inputNotice.textContent='';delete this.host.dataset.hidFailure;delete this.host.dataset.connectionLostCode;
  if(!(this.config?.workspaceSelected??this.config?.workspaceAuthorized)){await this.authorize();return;}
  const device=this.config?.devices.find(device=>device.id===deviceID);
  const deviceType=device?.deviceTypeIdentifier??'';
  this.body.dataset.modelFrame=phoneFrames.get(deviceType)??'';
  this.loading=true;this.phase='queued';this.stopDelivery();const generation=++this.generation;this.geometry++;this.frame=null;this.session=null;this.masks=null;this.surface.style.maskImage='';this.surface.style.borderRadius='';this.body.style.borderRadius='';this.connectionFailure=null;this.message.textContent='';this.picker.open=false;this.update();
  this.attaching=true;
  try{
   const result=await this.call('simulator_ui_attach',{viewerID:this.viewerID,deviceID,context:this.get().context,requestID:crypto.randomUUID()});
   if(generation!==this.generation||this.disposed)return;
   this.attaching=false;this.attached=true;
   if(result.activity)await this.wait(result.activity.id,generation,true);
   if(generation!==this.generation)return;
   const own=await this.call('simulator_ui_viewer_heartbeat',{viewerID:this.viewerID,visible:this.visible&&!panelIsHidden()});
   if(generation!==this.generation||this.disposed)return;
   this.session=own.session;
   if(!this.session)throw new Error(t('sim.v2.missingSession'));
   this.title.textContent=device?this.model(device):t('sim.v2.device');this.detail.textContent=device?`${device.name} · ${device.runtime}`:'';
   this.profile=this.config?.deviceProfiles?.[deviceType];this.body.className='sim-device '+(this.profile?.width?'profile':'neutral');
   let masks:typeof this.masks=null;
   try{masks=await this.call('simulator_ui_masks',{viewerID:this.viewerID});}catch{/* Device outlines are optional. */}
   if(generation!==this.generation||this.disposed)return;
   this.masks=masks;
   this.mode='connecting';this.phase='capture';this.message.textContent='';
  }
  catch(error){
   if(generation===this.generation){
    await this.detachViewer();
    if(generation===this.generation)this.showConnectionFailure('connect',this.error(error));
   }
  }finally{if(generation===this.generation){this.loading=false;this.queueBlocked=false;this.update();if(this.session){this.viewerChanged?.(this.session.deviceID);if(this.visible)void this.resume();}}}
 }
 private showConnectionFailure(action:ConnectionFailure['action'],detail:string){
  this.phase='error';this.connectionFailure={action};this.message.textContent=detail;
 }
 /** Queue time is unbounded; only the native operation decides completion. Disconnect invalidates this wait. */
 private async wait(id:string,generation=this.generation,connecting=false){
  const deadline=performance.now()+90000;
  for(let n=0;connecting||performance.now()<deadline;n++){
   const result=await this.tool('get_simulator_activity',{activityID:id});
   if(generation!==this.generation||this.disposed)throw new Error(t('sim.v2.changed'));
   const activity=result.activity as SimulatorActivity;
   if(activity.status==='succeeded')return result;
   if(!['queued','preparing','running'].includes(activity.status))throw new Error(activity.status==='unknown'?t('sim.v2.unknown'):activity.errorCode??t('sim.v2.commandFailed'));
   if(connecting){
    const step=activity.connectionStep;
    this.phase=activity.status==='queued'?'queued':step==='authorize'||step==='startSession'||step==='capture'?step:'connect';
    this.queueBlocked=this.phase==='queued'&&(result.state?.activities as SimulatorActivity[]|undefined)?.some(a=>a.id!==id&&a.status==='unknown'&&!a.queueReleased)===true;
    this.update();
   }
   await new Promise(resolve=>setTimeout(resolve,connecting||activity.status==='queued'?500:Math.min(500,50*2**Math.min(n,4))));
  }
  throw new Error(t('sim.v2.commandPending'));
 }
 /** Visibility changes must reach native in order; a frame requested while native is hidden is rejected. */
 private heartbeat(){
  const generation=this.generation;
  const pending=this.heartbeatChain.then(async()=>{
   if(!this.attached||this.disposed||generation!==this.generation)return;
   try{
    const own=await this.call('simulator_ui_viewer_heartbeat',{viewerID:this.viewerID,visible:this.visible&&!panelIsHidden()});
    if(generation!==this.generation||!this.attached||this.disposed)return;
    // Attach registers the viewer before the queued Apple handshake creates a session.
    // Its heartbeat must renew that lease without inventing a connection failure.
    if(!own.session&&this.loading)return;
    if(!own.session)throw Object.assign(new Error('noSession'),{code:'noSession'});
    if(this.session?.id!==own.session?.id||this.session?.revision!==own.session?.revision){this.geometry++;this.drag=null;}
    this.session=own.session;this.update();
   }catch(error){
    if(generation!==this.generation||!this.attached||this.disposed)return;
    const code=(error as {code?:unknown})?.code;
    if(typeof code==='string'&&['noSession','connectionLost','invalidResponse'].includes(code)&&!this.acting&&!this.loading&&!this.benchmarking){
     if(!this.visible||panelIsHidden()){this.stopDelivery();return;}
     void this.recoverPassive(code);return;
    }
    this.stopDelivery();this.attached=false;this.session=null;this.frame=null;this.showConnectionFailure('connect',t('sim.v2.connectionLost'));
    this.host.dataset.connectionLostCode=typeof code==='string'&&/^[a-zA-Z][a-zA-Z0-9]{0,63}$/.test(code)?code:'unavailable';setTooltip(this.message, this.host.dataset.connectionLostCode);this.update();
   }
  });
  this.heartbeatChain=pending;return pending;
 }
 /** Retry an expired viewer once after returning from a hidden chat. Never replay input. */
 private async recoverPassive(code:string){
  const deviceID=this.resumeAfterHide?this.session?.deviceID:undefined;
  this.resumeAfterHide=false;
  const detached=this.disconnect(),generation=this.generation;
  await detached;
  if(generation!==this.generation||this.disposed)return;
  if(deviceID){this.restoreDevice=deviceID;void this.resume();return;}
  this.showConnectionFailure('connect',t('sim.v2.connectionLost'));setTooltip(this.message, code);this.host.dataset.connectionLostCode=code;this.update();
 }

 private async resume(){
  if(!this.visible||panelIsHidden()||this.delivering||this.disposed)return;
  if(!this.session){
   const generation=this.generation;
   if(this.resetPending)await this.resetPending;
   if(!this.config&&this.phase!=='error')await this.load();
   if(generation!==this.generation||!this.visible||panelIsHidden()||this.loading||this.disposed||this.restoreDevice===undefined||!this.config||this.get().blocked||this.externalSimulatorBusy())return;
   const deviceID=this.restoreDevice??this.config.selectedDeviceID;
   this.restoreDevice=undefined;
   const device=this.config.devices.find(d=>d.id.toLowerCase()===deviceID?.toLowerCase()&&d.state==='Booted');
   if(device&&(this.config.workspaceSelected??this.config.workspaceAuthorized)){
    this.selectedDeviceID=device.id;
    this.revealFrame=true;
    this.selectionChanged?.();
    await this.connect(device.id);
   }
   return;
  }
  this.delivering=true;const epoch=++this.deliveryEpoch;await this.heartbeat();if(epoch!==this.deliveryEpoch||!this.delivering||!this.session||this.disposed||!this.visible||panelIsHidden())return;while(this.capturing&&epoch===this.deliveryEpoch)await new Promise(resolve=>setTimeout(resolve,30));await this.capture();if(epoch!==this.deliveryEpoch||!this.delivering)return;
  if(this.imageSource==='snapshots'){this.mode='snapshots';this.image.hidden=!this.frame;this.canvas.hidden=true;this.scheduleCapture();this.update();await this.prepareTouch();return;}
  try{const access=await this.call('simulator_ui_video',{viewerID:this.viewerID}) as VideoAccess;if(epoch!==this.deliveryEpoch||!this.delivering||!this.visible||panelIsHidden()||this.disposed)return;this.videoSizeKey='';this.fit();this.videoSocketURL=access.url??null;this.openCodeSocket=access.openCodeSocket===true;this.syncSourceControls();if(this.imageSource==='websocket'&&!this.socketAllowed(access.url))throw new Error('hostConnectionUnavailable');
   const automaticSocket=this.imageSource==='auto'&&this.openCodeSocket;
   this.automaticSocketFallback=automaticSocket?access:null;
   await this.attachVideo(access,automaticSocket||this.imageSource==='websocket'?'websocket':'mcp');
  }catch{if(epoch===this.deliveryEpoch)this.fallback('videoUnavailable');}
  if(epoch===this.deliveryEpoch&&this.delivering)await this.prepareTouch();
 }
 private videoFailed(reason:string){
  if(this.benchmarking){this.benchmarkFailure=reason;return;}
  const access=this.automaticSocketFallback;
  this.automaticSocketFallback=null;
  if(access&&this.delivering&&this.visible&&!panelIsHidden()){
   void this.attachVideo(access,'mcp').catch(()=>this.fallback(reason));
   return;
  }
  this.fallback(reason);
 }
 private attachVideo(access:VideoAccess,transport:'websocket'|'mcp'){
  return this.player.attach(access,transport,after=>this.call('simulator_ui_video_poll',{viewerID:this.viewerID,after,token:access.token}));
 }
 /** Explicit local diagnostic; both attempts share one helper, animation and encoded resolution. */
 private async compareVideo(durationMs=10000,transports:readonly ('websocket'|'mcp')[]=['websocket','mcp']){
  if(!this.session||!this.visible||this.benchmarking)return;
  this.stopDelivery();const epoch=this.deliveryEpoch;
  await this.heartbeat();if(!this.session||!this.visible||panelIsHidden()||epoch!==this.deliveryEpoch)return;
  while(this.capturing&&this.visible&&epoch===this.deliveryEpoch)await new Promise(resolve=>setTimeout(resolve,30));
  await this.capture();if(!this.frame||!this.visible||epoch!==this.deliveryEpoch){void this.resume();return;}
  this.delivering=true;this.benchmarking=true;this.update();
  const results:unknown[]=[];this.videoDiagnostics.hidden=false;this.videoDiagnostics.textContent=t('sim.v3.benchmarking');
  try{
   for(const transport of transports){
    if(!this.visible||panelIsHidden()||epoch!==this.deliveryEpoch)break;
    this.benchmarkFailure='';this.lastVideoMetrics=null;
    const access=await this.call('simulator_ui_video',{viewerID:this.viewerID}) as VideoAccess;
    if(!this.visible||panelIsHidden()||epoch!==this.deliveryEpoch)break;
    this.mode='connecting';this.canvas.hidden=true;this.image.hidden=!this.frame;this.update();this.videoSizeKey='';this.fit();const started=performance.now();
    await this.attachVideo(access,transport);
    while(this.player.firstPaintAt===null&&!this.benchmarkFailure&&performance.now()-started<8500){if(!await this.benchmarkWait(50,epoch))break;}
    let measured=false;
    if(this.player.firstPaintAt!==null&&!this.benchmarkFailure&&await this.benchmarkWait(2000,epoch)){
     this.player.beginMeasurement();measured=await this.benchmarkWait(durationMs,epoch);
    }
    const interrupted=!this.visible||panelIsHidden()||epoch!==this.deliveryEpoch;
    if(interrupted){this.player.stop();break;}
    this.player.stop();const metrics=this.player.metrics();
    results.push({transport,warmupMs:2000,totalDurationMs:Math.round(performance.now()-started),failure:this.benchmarkFailure||(!measured?'videoStartupTimeout':null),metrics,cspViolations:transport==='websocket'?this.player.diagnostics():[],qualified:measured&&!this.benchmarkFailure&&metrics.durationMs>=durationMs&&metrics.fps>=40&&metrics.latencySamples===metrics.frames&&metrics.p95ms!==null&&metrics.p95ms<=200});
    this.videoDiagnostics.textContent=JSON.stringify(results,null,2);
   }
  }catch(error){this.videoDiagnostics.textContent=this.error(error);}
  finally{this.benchmarking=false;if(this.visible&&epoch===this.deliveryEpoch){this.stopDelivery();void this.resume();}this.update();}
 }
 private async probeSecureVideo(){
  this.secureProbe?.abort();const controller=new AbortController();this.secureProbe=controller;
  this.videoDiagnostics.hidden=false;this.videoDiagnostics.textContent=t('sim.v3.benchmarking');
  const result=await probeSecureVideoSocket(controller.signal);
  if(this.secureProbe===controller&&!controller.signal.aborted&&!this.disposed){this.videoDiagnostics.textContent=JSON.stringify(result,null,2);this.secureProbe=null;}
 }
 /** Hidden or replaced viewers never complete a qualification window. */
 private async benchmarkWait(milliseconds:number,epoch:number){
  const deadline=performance.now()+milliseconds;
  while(performance.now()<deadline){
   if(!this.visible||panelIsHidden()||this.disposed||epoch!==this.deliveryEpoch||this.benchmarkFailure)return false;
   await new Promise(resolve=>setTimeout(resolve,Math.min(50,Math.max(1,deadline-performance.now()))));
  }
  return this.visible&&!panelIsHidden()&&!this.disposed&&epoch===this.deliveryEpoch&&!this.benchmarkFailure;
 }
 private fallback(reason:string){if(!this.visible||panelIsHidden()||!this.delivering)return;if(this.imageSource!=='auto'){this.player.stop();this.mode='connecting';this.canvas.hidden=true;this.image.hidden=true;this.message.hidden=false;this.message.textContent=t('sim.source.unavailable');setTooltip(this.message, reason);this.host.dataset.sourceFailure=reason;this.update();return;}void this.call('simulator_ui_video_stop',{viewerID:this.viewerID}).catch(()=>{});this.mode='snapshots';this.canvas.hidden=true;this.image.hidden=!this.frame;this.message.textContent=this.commandError??t('sim.v2.videoUnavailable');setTooltip(this.message, reason);this.update();this.scheduleCapture();}
 private scheduleCapture(){if(this.snapshotTimer)clearTimeout(this.snapshotTimer);if(this.delivering&&this.mode==='snapshots')this.snapshotTimer=setTimeout(async()=>{await this.capture();this.scheduleCapture();},350);}
 private capturing=false;
 private async capture(refresh=true){if(this.capturing||this.touch?.active||!this.attached||!this.visible||panelIsHidden()||this.acting||this.get().simulator?.busy)return;this.capturing=true;const requested=performance.now();const epoch=this.deliveryEpoch,generation=this.generation;
  try{const frame=await this.call('simulator_ui_frame',{viewerID:this.viewerID,refresh}) as Frame;if(generation!==this.generation||epoch!==this.deliveryEpoch||!this.visible)return;
   if(frame.sessionID!==this.session?.id||frame.mimeType!=='image/jpeg'||!Number.isFinite(frame.width)||!Number.isFinite(frame.height)||frame.width<=0||frame.height<=0)throw new Error(t('sim.v2.invalidFrame'));
   if(this.frame&&(frame.width!==this.frame.width||frame.height!==this.frame.height||frame.revision!==this.frame.revision)){this.geometry++;this.drag=null;}
   const image=new Image();image.src='data:image/jpeg;base64,'+frame.image;await image.decode();if(generation!==this.generation||epoch!==this.deliveryEpoch||!this.visible)return;
   if(this.mode!=='video'){await new Promise<void>(resolve=>requestAnimationFrame(()=>resolve()));if(generation!==this.generation||epoch!==this.deliveryEpoch||!this.visible)return;this.snapshotStart||=requested;this.snapshotCount++;this.snapshotLatencies.push(performance.now()-requested);if(this.snapshotLatencies.length>120)this.snapshotLatencies.shift();}this.frame=frame;this.resumeAfterHide=false;this.session.revision=frame.revision;this.session.ready=true;if(frame.width>frame.height&&!this.orientation.startsWith('landscape'))this.orientation='landscapeLeft';else if(frame.height>frame.width&&this.orientation.startsWith('landscape'))this.orientation='portrait';this.image.src=image.src;this.image.hidden=this.mode==='video'||!!this.host.dataset.sourceFailure&&this.imageSource!=='auto';void this.prepareTouch();this.message.textContent=this.commandError??(this.host.dataset.sourceFailure&&this.imageSource!=='auto'?t('sim.source.unavailable'):this.mode==='snapshots'&&this.imageSource==='auto'?t('sim.v2.videoUnavailable'):'');this.update();
  }catch(error){if(generation===this.generation&&epoch===this.deliveryEpoch&&this.visible){const code=error instanceof Error&&'code'in error?String(error.code):'';if(['noSession','connectionLost','invalidResponse'].includes(code)){
    await this.recoverPassive(code);
   }else if(!this.get().simulator?.busy)this.message.textContent=this.error(error);}}finally{this.capturing=false;}
 }
 private stopDelivery(){void this.touch?.cancel().catch(()=>{});this.secureProbe?.abort();this.secureProbe=null;this.automaticSocketFallback=null;this.deliveryEpoch++;this.delivering=false;this.player.stop();this.snapshotCount=0;this.snapshotStart=0;this.snapshotLatencies=[];if(this.snapshotTimer)clearTimeout(this.snapshotTimer);this.snapshotTimer=null;this.drag=null;this.frame=null;this.clearWheel();this.player.freeze(false);}
 private async command(action:Record<string,unknown>,allowText=false){
  if(this.inputSuspended)return false;
  const admittedGeneration=this.generation,admittedSession=this.session?.id;
  // Keep observations fresh without starting a helper between cancellation and Apple admission.
  this.inputSuspended=true;try{
  if(this.touch?.active||action.type==='orientation'&&this.inputSource==='hid'){try{await this.touch.cancel();await this.heartbeat();await this.capture();}catch{return false;}}
  if(!this.frame)await this.capture();
  if(admittedGeneration!==this.generation||admittedSession!==this.session?.id||!this.visible||panelIsHidden()||this.disposed)return false;
  if(this.blocked())return false;const keepFocus=document.activeElement===this.keyboard||document.activeElement===this.surface;const original=this.frame!,session=this.session!,revision=original.revision,generation=this.generation,epoch=this.deliveryEpoch,started=performance.now();let succeeded=false;
  this.acting=true;this.manualActivityID=crypto.randomUUID();this.rememberManualActivity(this.manualActivityID);this.commandError=null;this.host.dataset.lastActionStatus='pending';delete this.host.dataset.lastActionCode;if(!allowText)this.keyboardInput?.reset();this.update();
  try{const activity=await this.call('simulator_ui_viewer_action',{viewerID:this.viewerID,revision,requestID:this.manualActivityID,action});if(generation!==this.generation)return false;if(!activity||typeof activity.id!=='string')throw new Error(t('sim.v2.commandFailed'));this.manualActivityID=activity.id;this.rememberManualActivity(activity.id);const completed=await this.wait(activity.id,generation);if(generation!==this.generation)return false;if(action.type==='orientation'){this.orientation=String(action.orientation);this.geometry++;this.drag=null;}if(allowText&&completed.state?.session?.id===session.id&&completed.state.session.ready){this.session=completed.state.session;this.frame={...original,revision:this.session!.revision!};}else{await this.heartbeat();if(generation!==this.generation)return false;this.frame=null;}this.host.dataset.lastActionStatus='succeeded';this.host.dataset.manualCompletionMs=String(performance.now()-started);succeeded=true;return true;}
  catch(error){if(generation===this.generation){this.commandError=this.error(error);this.message.textContent=this.commandError;this.host.dataset.lastActionStatus='failed';const code=(error as {code?:unknown})?.code;this.host.dataset.lastActionCode=typeof code==='string'&&/^[a-zA-Z][a-zA-Z0-9]{0,63}$/.test(code)?code:'unavailable';}return false;}finally{if(generation===this.generation){if(!allowText)await this.refresh();if(generation===this.generation){this.acting=false;if(!allowText||!this.frame)await this.capture(false);}if(generation===this.generation){this.manualActivityID=null;
    // Only our confirmed scroll may rebase recent coalesced motion onto its fresh observation.
    if(this.wheelCommand&&this.wheel){if(succeeded&&epoch===this.deliveryEpoch&&this.session?.id===session.id&&this.frame?.revision===revision+1&&this.frame.width===original.width&&this.frame.height===original.height&&performance.now()-this.wheel.at<=200){this.wheel.geometry=this.geometry;this.wheel.revision=this.frame.revision;}else this.clearWheel();}
    this.update();if(keepFocus&&this.visible&&document.activeElement===document.body)this.keyboard.focus({preventScroll:true});}}}
  }finally{if(admittedGeneration===this.generation){this.inputSuspended=false;void this.prepareTouch();}}
 }
 // MARK: - Viewer commands and presentation
 private closeMenu(){
  this.menu.open=false;
  this.menuList.hidden=true;
  this.menu.querySelector('summary')?.focus({preventScroll:true});
 }

 /** Retain the disclosure and its commands during polling so keyboard focus survives. */
 private renderMenu(){
  if(!this.menuChecks.length){
   const item=(label:string,action:()=>void,disabled:()=>boolean,target:HTMLElement=this.menuList)=>{
    const control=button(label,()=>{if(disabled())return;if(this.menuList.contains(target))this.closeMenu();action();},false,'quiet');
    target.append(control);
    this.menuChecks.push(()=>{control.disabled=disabled();});
    return control;
   };
   const deviceCommands=el('div','sim-menu-group');
   this.menuList.append(deviceCommands);
   const frame=button(t('sim.v2.showFrame'),()=>{
    if(this.drag||this.touch.active)return;
    this.frameVisible=!this.frameVisible;
    this.body.dataset.frame=this.frameVisible?'visible':'hidden';
    frame.setAttribute('aria-pressed',String(this.frameVisible));
    this.fit();
   },false,'quiet sim-frame-toggle');
   frame.setAttribute('aria-pressed','true');
   deviceCommands.append(frame);
   item(t('sim.v2.install'),()=>void this.install(),()=>!this.session||!this.get().context||this.blocked(),deviceCommands);
   item(t('sim.v2.reconnect'),()=>{const id=this.session?.deviceID;if(id)void this.connect(id);},()=>!this.session||this.loading||this.acting||this.benchmarking,deviceCommands);
   item(t('sim.v2.refresh'),()=>void this.capture(),()=>!this.session||this.blocked(),deviceCommands);
   const orientations=el('details','sim-orientations');
   orientations.append(el('summary','',t('sim.v2.orientations')));deviceCommands.append(orientations);
   for(const [value,key]of [['portrait','portrait'],['landscapeLeft','landscapeLeft'],['landscapeRight','landscapeRight'],['portraitUpsideDown','upsideDown']]){
    item(t('sim.v2.'+key),()=>void this.command({type:'orientation',orientation:value}),()=>this.blocked(),orientations);
   }
   const disconnect=item(t('sim.v2.disconnect'),()=>void this.disconnectViewer(),()=>!this.session||this.acting||this.loading||this.benchmarking||this.get().simulator?.busy===true||this.get().blocked,deviceCommands);
   disconnect.classList.add('sim-disconnect');
   this.menuChecks.push(()=>{
    deviceCommands.hidden=!this.session;
    frame.disabled=!!this.drag||this.touch.active;
    if(!this.menu.open)orientations.open=false;
   });
   item(t('sim.v2.refreshDevices'),()=>{this.config=null;void this.load();},()=>this.loading||this.acting);
   item(t('sim.v2.workspace'),()=>void this.authorize(),()=>this.loading||this.acting);
   if(this.developerControls){
    const diagnosticBlocked=()=>!this.session||this.loading||this.acting||this.benchmarking;
    item(t('sim.v3.compareVideo'),()=>void this.compareVideo(),diagnosticBlocked,this.diagnosticActions);
    item(t('sim.v3.longMCPVideo'),()=>void this.compareVideo(90000,['mcp']),diagnosticBlocked,this.diagnosticActions);
    item(t('sim.v3.probeWSS'),()=>void this.probeSecureVideo(),()=>this.benchmarking||this.secureProbe!==null,this.diagnosticActions);
   }
  }
  for(const check of this.menuChecks)check();
 }
 private async install(){
  const context=this.get().context;
  if(this.blocked()||!this.session||!context)return;
  const generation=this.generation,sessionID=this.session.id;
  this.acting=true;this.update();
  try{
   const activity=await this.tool('install_simulator_app',{context,sessionID,requestID:crypto.randomUUID()});
   if(generation!==this.generation)return;
   await this.wait(activity.id,generation);
   if(generation!==this.generation)return;
   await this.heartbeat();
   if(generation===this.generation)this.frame=null;
  }catch(error){
   if(generation===this.generation)this.message.textContent=this.error(error);
  }finally{
   if(generation===this.generation){
    this.acting=false;
    await this.refresh();
    if(generation===this.generation)await this.capture(false);
    if(generation===this.generation)this.update();
   }
  }
 }
 private async detachViewer(){
  if(this.detachPending)return this.detachPending;
  if(!this.attached&&!this.attaching)return;
  this.attached=false;this.attaching=false;
  const pending=(async()=>{
   try{await this.call('simulator_ui_detach',{viewerID:this.viewerID});}catch{/* The native lease also expires without heartbeats. */}
  })();
  this.detachPending=pending;
  try{await pending;}finally{if(this.detachPending===pending)this.detachPending=null;}
 }
 private async disconnect(){
  this.setExpanded(false);this.keyboardInput?.reset();this.hidFailure='';this.inputNotice.textContent='';
  delete this.host.dataset.hidFailure;delete this.body.dataset.modelFrame;
  this.generation++;this.loading=false;this.phase='idle';this.pickerPolling=null;this.connectionFailure=null;this.queueBlocked=false;
  this.acting=false;this.inputSuspended=false;this.keyboardSending=false;this.manualActivityID=null;
  this.stopDelivery();this.geometry++;this.session=null;this.frame=null;this.image.hidden=true;this.canvas.hidden=true;
  const detaching=this.detachViewer();
  this.title.textContent=t('sim.v2.title');this.detail.textContent='';this.profile=undefined;this.message.textContent='';this.update();
  await detaching;
 }
 private videoLabel(){return t(this.canvas.dataset.videoTransport==='mcp'?'sim.v3.videoMCP':'sim.v3.videoWebSocket');}
 private showMetrics(metrics?:VideoMetrics){if(!this.session){this.metrics.textContent=t('sim.v2.disconnected')+' · — FPS · — мс';return;}const sorted=[...this.snapshotLatencies].sort((a,b)=>a-b),fps=metrics?(metrics.frames>=30?metrics.fps:null):(this.snapshotCount>=3?this.snapshotCount/Math.max(.001,(performance.now()-this.snapshotStart)/1000):null),latency=metrics?.p95ms??(sorted.length>=3?sorted[Math.ceil(sorted.length*.95)-1]:null);this.metrics.textContent=`${this.mode==='video'?this.videoLabel():this.session?t('sim.v2.snapshots'):t('sim.v2.disconnected')} · ${fps!==null&&Number.isFinite(fps)?fps.toFixed(1):'—'} FPS · ${metrics?'≈ p95':t('sim.v3.requestPaint')} ${latency===null?'—':Math.round(latency)+' мс'}`;}
 // Keep the approved 326px viewport usable when controls exceed the host height;
 // this card scrolls with the panel instead of shrinking its touch targets.
 /** Fit the framebuffer inside its decorative contour; input and video size use the inner surface. */
 private fit(){
  const geometry=this.frame??this.touch.geometry;
  if(!geometry||!this.viewport.clientWidth)return;
  const mask=this.masks?.[this.orientation];
  this.surface.style.maskImage=mask?`url(data:image/png;base64,${mask})`:'';
  const bodyStyle=getComputedStyle(this.body), viewportStyle=getComputedStyle(this.viewport);
  const border=parseFloat(bodyStyle.borderTopWidth);
  const showPhoneFrame=!!this.body.dataset.modelFrame&&this.frameVisible&&this.host.classList.contains('simulator-expanded-view');
  const landscape=geometry.width>geometry.height;
  const frameWidth=geometry.width*(showPhoneFrame?(landscape?phoneFrameScale.height:phoneFrameScale.width):1);
  const frameHeight=geometry.height*(showPhoneFrame?(landscape?phoneFrameScale.width:phoneFrameScale.height):1);
  const horizontalInsets=parseFloat(viewportStyle.paddingLeft)+parseFloat(viewportStyle.paddingRight)+border*2;
  const verticalInsets=parseFloat(viewportStyle.paddingTop)+parseFloat(viewportStyle.paddingBottom)+border*2;
  const chrome=Array.from(this.host.children).reduce((height,child)=>{
   // Expanding the menu below the toolbar must leave the touch surface in place.
   if(!(child instanceof HTMLElement)||child===this.viewport||child===this.menuList||!child.offsetHeight)return height;
   const style=getComputedStyle(child);
   return height+child.offsetHeight+parseFloat(style.marginTop)+parseFloat(style.marginBottom);
  },0);
  const compact=this.host.closest('.compact-simulator-view:not(.expanded)');
  const available=compact?120:Math.max(326,Math.min(680,innerHeight-chrome-(this.expanded?32:64)));
  const scale=Math.min(Math.max(1,this.viewport.clientWidth-horizontalInsets)/frameWidth,(available-verticalInsets)/frameHeight);
  const orientation=landscape?(this.orientation==='landscapeRight'?3:1):(this.orientation==='portraitUpsideDown'?2:0);
  const radii=this.profile?.radii;
  if(radii?.length===4){
   const oriented=radii.map((_,i)=>Math.max(0,radii[(i+orientation)%4]*scale));
   this.surface.style.borderRadius=oriented.map(radius=>radius+'px').join(' ');
   this.body.style.borderRadius=oriented.map(radius=>radius+border+'px').join(' ');
  }
  if(showPhoneFrame){
   // Rotate the decorative body as a whole. The interactive surface stays in framebuffer coordinates.
   const width=(landscape?frameHeight:frameWidth)*scale;
   const height=(landscape?frameWidth:frameHeight)*scale;
   const sideRail=(width-width/phoneFrameScale.width)/2;
   const endRail=(height-height/phoneFrameScale.height)/2;
   const screenCorners=(radii?.length===4?radii:[62,62,62,62]).map(radius=>Math.max(0,radius*scale));
   this.phoneFrame.style.width=width+'px';
   this.phoneFrame.style.height=height+'px';
   this.phoneFrame.style.borderRadius=screenCorners.map(radius=>radius+sideRail+'px').join(' ')+' / '+screenCorners.map(radius=>radius+endRail+'px').join(' ');
   this.phoneFrame.style.setProperty('--phone-rail',sideRail+'px');
   this.phoneFrame.style.rotate=-90*orientation+'deg';
  }
  this.body.style.width=Math.max(1,geometry.width*scale)+'px';
  this.body.style.height=Math.max(1,geometry.height*scale)+'px';
  this.viewport.style.height=Math.min(available,frameHeight*scale+verticalInsets)+'px';
  if(!this.delivering||!this.config?.capabilities)return;
  const width=Math.max(2,Math.min(4096,Math.ceil(this.surface.clientWidth*devicePixelRatio)));
  const height=Math.max(2,Math.min(4096,Math.ceil(this.surface.clientHeight*devicePixelRatio)));
  const key=width+'x'+height;
  if(key===this.videoSizeKey)return;
  this.videoSizeKey=key;
  this.host.dataset.videoRequestedSize=key;
  void this.call('simulator_ui_video_size',{viewerID:this.viewerID,width,height}).then(()=>{delete this.host.dataset.videoSizeFailure;}).catch(error=>{if(this.videoSizeKey===key)this.videoSizeKey='';this.host.dataset.videoSizeFailure=this.error(error);});
 }

 private setExpanded(value:boolean){
  if(value===this.expanded)return;
  this.expanded=value;
  this.host.classList.toggle('sim-maximized',value);
  this.expand.textContent=t(value?'sim.v2.shrink':'sim.v2.expand');
  this.expand.setAttribute('aria-pressed',String(value));
  if(value){
   let node:HTMLElement|null=this.host;
   while(node?.parentElement){
    for(const sibling of Array.from(node.parentElement.children)){
     if(sibling!==node&&sibling instanceof HTMLElement&&!sibling.inert){sibling.inert=true;this.isolated.push(sibling);}
    }
    node=node.parentElement;
   }
   this.surface.focus({preventScroll:true});
  }else{
   for(const sibling of this.isolated)sibling.inert=false;
   this.isolated=[];
   if(this.visible&&!this.disposed)this.expand.focus({preventScroll:true});
  }
  this.fit();
 }
 // MARK: - Image-relative gestures and committed text input
 private point(x:number,y:number,rect=this.surface.getBoundingClientRect()){const frame=(this.frame??this.touch.geometry)!;return{x:Math.max(0,Math.min(frame.width-.01,(x-rect.left)/rect.width*frame.width)),y:Math.max(0,Math.min(frame.height-.01,(y-rect.top)/rect.height*frame.height))};}
 private hidPointerEnding=false;
 private focusInput=()=>{if(this.visible&&!panelIsHidden())void this.touchEnded();};
 private blurInput=()=>{if(this.touch.active)void this.touch.cancel().then(()=>this.touchEnded()).catch(()=>{});this.drag=null;this.clearWheel();this.player.freeze(false);};
 private bindInput(){
  this.surface.onpointerdown=event=>{if(this.inputSource==='hid'){if(event.button!==0||this.blocked(false)||!this.touch.ready||this.touch.active)return;event.preventDefault();this.keyboard.focus({preventScroll:true});this.hidPointerEnding=false;if(this.touch.down({...this.point(event.clientX,event.clientY),timestamp:event.timeStamp}))this.surface.setPointerCapture(event.pointerId);return;}if(event.button!==0||this.blocked())return;event.preventDefault();this.keyboard.focus({preventScroll:true});this.drag={pointer:event.pointerId,x:event.clientX,y:event.clientY,time:performance.now(),geometry:this.geometry,revision:this.frame!.revision,rect:this.surface.getBoundingClientRect()};this.surface.setPointerCapture(event.pointerId);this.player.freeze(true);};
  this.surface.onpointermove=event=>{if(this.inputSource==='hid'&&this.surface.hasPointerCapture(event.pointerId))this.touch.move({...this.point(event.clientX,event.clientY),timestamp:event.timeStamp});};
  this.surface.onpointercancel=()=>{if(this.touch.active)void this.touch.cancel().then(()=>this.touchEnded()).catch(()=>{});this.drag=null;this.player.freeze(false);};this.surface.onlostpointercapture=()=>{if(this.touch.active&&!this.hidPointerEnding)void this.touch.cancel().then(()=>this.touchEnded()).catch(()=>{});this.drag=null;this.player.freeze(false);};
  this.surface.onpointerup=event=>{if(this.inputSource==='hid'){this.hidPointerEnding=true;this.touch.up({...this.point(event.clientX,event.clientY),timestamp:event.timeStamp});return;}const drag=this.drag;this.drag=null;this.player.freeze(false);if(!drag||drag.pointer!==event.pointerId||drag.geometry!==this.geometry||drag.revision!==this.frame?.revision||this.blocked())return;const start=this.point(drag.x,drag.y,drag.rect),end=this.point(event.clientX,event.clientY,drag.rect);void this.command(Math.hypot(event.clientX-drag.x,event.clientY-drag.y)<6?{type:'tap',...end}:{type:'swipe',...start,endX:end.x,endY:end.y,duration:Math.max(.05,Math.min(2,(performance.now()-drag.time)/1000))});};
  this.surface.addEventListener('wheel',event=>{
   if(event.ctrlKey)return;
   if(this.inputSource==='hid'){if(this.blocked(false)||!this.touch.ready)return;event.preventDefault();const rect=this.surface.getBoundingClientRect(),frame=(this.frame??this.touch.geometry)!,factor=event.deltaMode===1?16:event.deltaMode===2?rect.height:1;this.touch.wheel({...this.point(event.clientX,event.clientY),timestamp:event.timeStamp},event.deltaX*factor/rect.width*frame.width,event.deltaY*factor/rect.height*frame.height);return;}
   const canAccumulate=this.wheelCommand&&this.acting&&this.visible&&!panelIsHidden()&&this.frame&&!this.loading&&!this.benchmarking&&!this.get().blocked&&!this.externalSimulatorBusy();
   if(!canAccumulate&&this.blocked()){this.clearWheel();return;}event.preventDefault();
   const frame=this.frame!,rect=this.surface.getBoundingClientRect(),point=this.point(event.clientX,event.clientY),factor=event.deltaMode===1?16:event.deltaMode===2?rect.height:1,now=performance.now();
   if(!this.wheel||now-this.wheel.at>200)this.wheel={...point,dx:0,dy:0,geometry:this.geometry,revision:frame.revision,at:now};
   // Keep one current remainder, bounded to less than a screen. Never queue wheel commands.
   this.wheel.dx=Math.max(-frame.width*.45,Math.min(frame.width*.45,this.wheel.dx+event.deltaX*factor/rect.width*frame.width));this.wheel.dy=Math.max(-frame.height*.45,Math.min(frame.height*.45,this.wheel.dy+event.deltaY*factor/rect.height*frame.height));this.wheel.at=now;
   if(!this.wheelCommand&&!this.wheelTimer)void this.flushWheel();
  },{passive:false});
  this.keyboard.addEventListener('compositionstart',()=>{this.composing=true;});this.keyboard.addEventListener('compositionend',()=>{this.composing=false;this.collectText();});this.keyboard.oninput=()=>{if(!this.composing)this.collectText();};
  this.keyboard.onpaste=event=>{event.preventDefault();if(!this.canAcceptKeyboard())return;this.enqueueText(event.clipboardData?.getData('text/plain')??'');};
  this.keyboard.onkeydown=event=>{if(event.isComposing||this.composing||event.key==='Tab')return;const key=({Backspace:'backspace',Enter:'return',Delete:'forwardDelete'} as Record<string,string>)[event.key];if(key){event.preventDefault();if(!this.config?.capabilities?.keys.includes(key)){this.inputNotice.textContent=t('sim.v2.unsupportedKey').replace('{key}',event.key);return;}if(!this.canAcceptKeyboard())return;this.inputNotice.textContent='';if(!this.keyboardInput.key(key))this.message.textContent=t('sim.v2.pasteTooLarge');}else if(event.key.startsWith('Arrow')||event.key==='Home'||event.key==='End'){event.preventDefault();this.inputNotice.textContent=t('sim.v2.unsupportedKey').replace('{key}',event.key);}};
 }
 /** Immediate leading dispatch; only the next bounded remainder waits one frame. */
 private async flushWheel(){
  this.wheelTimer=null;const wheel=this.wheel;this.wheel=null;
  if(!wheel||performance.now()-wheel.at>200||wheel.geometry!==this.geometry||wheel.revision!==this.frame?.revision||this.blocked())return;
  const frame=this.frame!,endX=Math.max(0,Math.min(frame.width-.01,wheel.x-wheel.dx)),endY=Math.max(0,Math.min(frame.height-.01,wheel.y-wheel.dy));if(Math.hypot(endX-wheel.x,endY-wheel.y)<.01)return;
  this.host.dataset.wheelDispatchMs=String(performance.now()-wheel.at);this.wheelCommand=true;
  try{if(!await this.command({type:'swipe',x:wheel.x,y:wheel.y,endX,endY,duration:.08}))this.clearWheel();}
  finally{this.wheelCommand=false;if(this.wheel&&!this.blocked())this.wheelTimer=setTimeout(()=>void this.flushWheel(),16);else this.clearWheel();}
 }
 private clearWheel(){this.wheel=null;if(this.wheelTimer)clearTimeout(this.wheelTimer);this.wheelTimer=null;}
 private collectText(){const text=this.keyboard.value;this.keyboard.value='';this.enqueueText(text);}
 /** Only this viewer's own keyboard stream may accept input while its command is running. */
 private canAcceptKeyboard(){
  if(!this.visible||panelIsHidden()||this.disposed||!this.session||this.loading||this.benchmarking||this.switchingSource||this.get().blocked)return false;
  if(this.externalSimulatorBusy())return false;
  return this.keyboardSending||!this.acting&&!!(this.frame||this.touch.ready);
 }
 private enqueueText(text:string){if(!text||!this.canAcceptKeyboard())return;if(!this.keyboardInput.text(text))this.message.textContent=t('sim.v2.pasteTooLarge');}
 private error(error:unknown){const code=(error as {code?:unknown})?.code??(error instanceof Error?error.message:'');return typeof code==='string'&&(ru as Record<string,string>)['sim.error.'+code]?t('sim.error.'+code):error instanceof Error?error.message:t('sim.v2.connectionFailed');}
 async dispose(){this.disposed=true;this.resizeObserver.disconnect();this.setExpanded(false);clearInterval(this.heartbeatTimer);this.keyboardInput.reset();window.removeEventListener('focus',this.focusInput);window.removeEventListener('blur',this.blurInput);document.removeEventListener('visibilitychange',this.visibilityChanged);window.removeEventListener('keydown',this.escape,true);window.removeEventListener('resize',this.resized);await this.disconnect();}
}
