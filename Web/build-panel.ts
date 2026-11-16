import {element as node,setTooltip} from './ui-kit';
// Created by Василий Маслов on 09.10.2026.
type Context = {checkoutId:string;branch:string;sha:string;xcode:string;[key:string]:unknown};
export type BuildDraft = {operation:'build'|'test';backend:'cli'|'xcodeMCP';scheme:string;configuration:string;destinationID:string;testPlan:string;testIdentifiers:string[];testTarget?:string|null;workspaceTab:string;platform?:string};
type Product = {path:string;name:string;bundleIdentifier:string};
export type BuildRecord = {queueReleased?:boolean;xcodeCheckInProgress?:boolean;runDiagnostic?:{category:string;step:string;message:string}|null;xcodeRecovery?:{state:string;message:string}|null;id:string;status:string;phase:string;source:string;actionKey?:string;startedAt?:string|null;finishedAt?:string|null;createdAt:string;canCancel:boolean;xcodeRequestID?:string|null;context:Context;parameters:{testCount?:number;scheme:string;operation:string;backend?:string;intent?:string|null;destinationID:string};stage?:string|null;products?:Product[]|null;selectedProductID?:string|null;destinationName?:string|null;completedStages?:number|null;progressTotal?:number;progressFraction?:number|null;errorCode?:string|null;completedTestCount?:number|null;selectedTestCount?:number|null;queuePosition?:number|null;workflowPendingCount?:number|null;verificationSummary?:{verdict:string;methodCount:number;caseCount:number;caseCoverage?:string|null}|null};
type CatalogueProgress = {phase:string;completed:number;total:number;startedAt:string};
type Catalogue = {schemes:string[];configurations:string[];destinations:{id:string;name:string;platform?:string}[];testPlans:string[];testTargets?:{name:string;testPlan:string}[]};
type ResourceState = {blocking:boolean;status:string;title:string;platform:string;resourceID:string|null;expectedVersion:string|null;canRecover:boolean;admitting:boolean;activity?:{id:string;status:string;phase:string;canCancel:boolean;startedAt:number;finishedAt:number|null;error:string|null}};
const key=(value:unknown):string=>JSON.stringify(value,(_k,v)=>v&&typeof v==='object'&&!Array.isArray(v)?Object.fromEntries(Object.keys(v).sort().map(k=>[k,v[k]])):v);
const pending=(record?:BuildRecord)=>!!record&&['queued','preparing','running'].includes(record.status);

/** A retained control surface and anchored popover share one draft in every size. No action discloses Extended. */
export class BuildPanel {
 readonly host=node('div','','build-card-controls');
 private popup=node('div','','build-popover');
 private context:Context|null=null;
 private records:BuildRecord[]=[];
 private draft:BuildDraft={operation:'build',backend:'cli',scheme:'',configuration:'Debug',destinationID:'',testPlan:'',testIdentifiers:[],workspaceTab:''};
 private catalogue:Catalogue|null=null;private loadedAt=0;
 private catalogueProgress:CatalogueProgress|null=null;private catalogueStatus=false;
 private resources:ResourceState|null=null;private resourceLoading=false;private resourceLoadedAt=0;private resourceError='';
 private developerDirectory='';private workspaces:Record<string,string>={};private xcodeConfirmed=false;
 private presentationID:string|null|undefined;private viewed=new Set<string>();
 private mode=''; private action='tests'; private popupKind=''; private anchor:HTMLElement|null=null;
 private revision=0; private loading=false; private submitting=false; private error=''; private saveTimer:ReturnType<typeof setTimeout>|undefined;
 private content=node('div'); private status=node('div','','build-current-work'); private issue=node('p','','error');
 private recoveryRequests=new Set<string>();private confirmingReleaseID:string|null=null;
 private activeSignature='';private previousStatuses=new Map<string,string>();private requests=new Map<string,string>();
 private selectedViewerDevice:string|null=null;private runDestinationOverridden=false;
 constructor(private tool:(name:string,args?:Record<string,unknown>)=>Promise<any>,private t:(key:string)=>string,private refresh:()=>Promise<void>,private details:(id:string)=>void,private openSimulator:()=>void=()=>{},private taskDetails:(id:string)=>void=()=>{},private simulatorDevice:()=>string|null=()=>null) {
  this.host.dataset.blockControl='true';this.popup.dataset.blockControl='true';this.popup.setAttribute('popover','auto');this.popup.setAttribute('role','dialog');this.popup.setAttribute('aria-label',t('build.parameters.title'));document.body.append(this.popup);
  this.host.append(this.content,this.status,this.issue);
  this.host.addEventListener('click',event=>{if(this.mode==='extended'||event.target instanceof Element&&event.target.closest('button,select,[role=button]'))return;this.openFailure();});
  this.popup.addEventListener('keydown',event=>{if(event.key==='Escape')event.stopPropagation();});
  this.popup.addEventListener('toggle',event=>{if((event as ToggleEvent).newState==='closed'){this.popupKind='';this.anchor?.focus();}});
 }
 update(host:HTMLElement,mode:'mini'|'full'|'extended',context:Context|null,records:BuildRecord[],blocked=false,presentationID?:string|null) {
  if(this.host.parentElement!==host)host.append(this.host);
  const changed=key(context)!==key(this.context);
  if(changed){this.selectedViewerDevice=null;this.runDestinationOverridden=false;this.revision++;this.confirmingReleaseID=null;this.loading=false;this.requests.clear();this.resources=null;this.resourceLoading=false;this.resourceLoadedAt=0;this.resourceError='';this.context=context?structuredClone(context):null;this.catalogue=null;this.loadedAt=0;this.xcodeConfirmed=false;this.workspaces={};this.close();this.mode='';this.error='';this.records=[];void this.load(true);}
  this.records=records.filter(r=>r.context.checkoutId===context?.checkoutId&&r.context.sha===context?.sha&&r.context.branch===context?.branch&&(!context?.xcode||r.context.xcode===context.xcode)&&r.context.profileID===context?.profileID&&r.context.profileRevision===context?.profileRevision&&(r.context.appleTarget===undefined||key(r.context.appleTarget)===key(context?.appleTarget)));
  this.presentationID=presentationID;this.host.inert=blocked;
  if(this.mode!==mode){this.mode=mode;this.renderControls();this.renderStatus();}
  const record=this.current,signature=key([record?.id,record?.status,record?.stage,record?.products,record?.progressFraction,record?.canCancel,record?.xcodeRequestID,record?.errorCode,record?.source,record?.queuePosition,record?.workflowPendingCount,record?.selectedTestCount,record?.parameters.testCount,record?.verificationSummary,record?.runDiagnostic,record?.xcodeRecovery,record?.xcodeCheckInProgress,record?.queueReleased]);
  if(signature!==this.activeSignature){this.activeSignature=signature;this.renderStatus();if(record?.status==='succeeded'){const id=record.id;setTimeout(()=>{if(this.activeSignature===signature&&this.records.some(r=>r.id===id)){this.activeSignature='';this.renderStatus();this.updateControls();}},Math.max(0,5000-(Date.now()-Date.parse(record.finishedAt??record.createdAt))));}if(record?.parameters.intent==='catalogue'&&record.status==='succeeded')void this.load(true);if(record?.stage==='products'&&pending(record)&&(record.products?.length??0)>1&&!record.selectedProductID)this.open('products',this.host);}
  const current=this.current;
  if(current){const previous=this.previousStatuses.get(current.id);this.previousStatuses.set(current.id,current.status);if(previous&&previous!==current.status&&current.status==='succeeded'&&current.parameters.intent==='run')queueMicrotask(this.openSimulator);}
  if(this.popupKind==='products'&&(!pending(current)||current?.selectedProductID))this.close();
  this.updateControls();this.tick();
  if(this.context&&Date.now()-this.resourceLoadedAt>=(this.resourcePending?1000:10000))void this.loadResources();
 }
 private get current(){
  if(this.presentationID!==undefined){const selected=this.records.find(r=>r.id===this.presentationID);return selected?.status==='succeeded'&&Date.now()-Date.parse(selected.finishedAt??selected.createdAt)>=5000?undefined:selected;}
  const recent=this.records.find(r=>r.status==='succeeded'&&Date.now()-Date.parse(r.finishedAt??r.createdAt)<5000);
  if(recent&&!this.records.some(r=>pending(r)||['failed','interrupted','unknown'].includes(r.status)))return recent;
  return this.records.find(pending)??this.records.find(r=>r.status==='unknown'&&(r as any).queueReleased!==true)??this.records.find(r=>['failed','interrupted','unknown'].includes(r.status)&&!this.viewed.has(r.id));
 }
 openFailure(){const record=this.current;if(!record||pending(record))return false;this.details(record.id);return true;}
 /** Viewing output acknowledges presentation only; it never releases an unknown operation. */
 resultOpened(id:string){const record=this.records.find(r=>r.id===id);if(!record||!['failed','interrupted','unknown'].includes(record.status))return;
  void this.call('viewed',{}, {activityID:id}).then(()=>{this.viewed.add(id);return this.refresh();}).catch(error=>{this.error=String(error);this.updateControls();});
 }
 private get testsCompatible(){return this.isRunDestinationCompatible(this.draft.destinationID)&&!!this.catalogue?.testTargets?.some(t=>t.name===this.draft.testTarget);}
 private get busy(){return this.submitting||this.records.some(r=>pending(r)||r.status==='unknown'&&(r as any).queueReleased!==true)||this.resourcePending;}
 private get resourcePending(){return !!this.resources&&(this.resources.admitting||!!this.resources.activity&&['queued','running','verifying'].includes(this.resources.activity.status));}
 private get resourceFailure(){return !!this.resources?.blocking&&this.resources.activity?.status==='failed';}
 private get showsResourceActivity(){return !pending(this.current)&&(this.resourcePending||this.resourceFailure);}
 private get resourcePlatform(){return this.catalogue?.destinations.find(d=>d.id===(this.action==='run'?this.runDestinationID:this.draft.destinationID))?.platform??this.draft.platform??'ios';}
 /** The viewer supplies a default for Run. An explicit picker change can override it until the viewer changes. */
 simulatorSelectionChanged(){
  const selected=this.simulatorDevice()?.toLowerCase()??null;
  if(this.selectedViewerDevice!==selected){this.selectedViewerDevice=selected;this.runDestinationOverridden=false;}
  this.updateControls();
 }
 private get runDestinationID(){
  const selected=this.simulatorDevice()?.toLowerCase();
  if(!selected||this.runDestinationOverridden&&this.selectedViewerDevice===selected)return this.draft.destinationID;
  return this.catalogue?.destinations.find(d=>d.id.toLowerCase()===selected&&d.platform!=='tvos')?.id??'';
 }
 private get runCompatible(){return this.isRunDestinationCompatible(this.runDestinationID);}
 private isRunDestinationCompatible(destinationID:string){return !!this.context&&!!this.catalogue?.schemes.includes(this.draft.scheme)&&!!this.catalogue?.configurations.includes(this.draft.configuration)&&!!this.catalogue?.destinations.some(d=>d.id===destinationID&&d.platform!=='tvos');}
 private get compatible(){return !!this.context&&!!this.catalogue?.schemes.includes(this.draft.scheme)&&!!this.catalogue?.configurations.includes(this.draft.configuration)&&!!this.catalogue?.destinations.some(d=>d.id===this.draft.destinationID);}

 private button(label:string,action:(button:HTMLButtonElement)=>void,cls=''){const button=node('button',this.t(label),cls);button.type='button';button.onclick=()=>action(button);return button;}
 private renderControls(){
  this.host.dataset.mode=this.mode;this.content.className='';this.content.replaceChildren();
  if(this.mode==='extended'){
   const tabs=node('div','','build-tabs');tabs.setAttribute('role','tablist');tabs.setAttribute('aria-label',this.t('build.action'));
   for(const action of ['build','run','tests']){const tab=this.button('build.tab.'+action,()=>{this.action=action;this.renderControls();this.renderStatus();this.updateControls();});tab.setAttribute('role','tab');tab.setAttribute('aria-selected',String(this.action===action));tabs.append(tab);}
   this.content.append(tabs,this.settings());
   if(this.resources?.blocking){
    const recovery=node('div','','build-resource-block');recovery.append(this.resourceReason(),this.recoveryButton());this.content.append(recovery);
   }else{
    if(this.action==='tests')this.content.append(this.testPicker());
    this.content.append(this.actionButton(this.action,true));
   }
   if(this.records[0])this.content.append(this.button('build.output',()=>this.details(this.records[0].id),'quiet'));
  }else{
   this.content.className=this.mode==='full'?'build-full-controls':'build-mini-controls';
   if(this.mode==='full')this.content.append(this.selections(true,true));else{
    const summary=this.button('build.parameters.title',b=>this.open('settings',b),'build-parameter-summary');summary.dataset.parameters='';
    const arrow=node('span','⌄','build-parameter-arrow');arrow.setAttribute('aria-hidden','true');
    summary.replaceChildren(node('span','','build-parameter-value'),arrow);this.content.append(summary,this.targetField());
   }
   const actions=node('div','','build-launch-actions');
   if(this.resources?.blocking){
    actions.append(this.resourceReason(true));
    actions.append(this.recoveryButton());
   }else{
    actions.append(this.actionButton('tests',true),this.actionButton('run'));
   }
   this.content.append(actions);
  }
 }
 private actionButton(action:string,primary=false,compact=this.mode!=='extended'){const button=this.button(action==='tests'?'build.tests.runTarget':action==='run'&&compact?'build.action.run.compact':'build.action.'+action,b=>{
  this.action=action;if(action==='tests'){void this.execute(action);return;}
  if(!(action==='run'?this.runCompatible:this.compatible))this.open('settings',b);else void this.execute(action);
 },primary?'primary build-action':'build-action');button.dataset.buildAction=action;return button;}
 private field(field:'scheme'|'destinationID'|'testTarget'|'configuration',label:string,compact=false){const row=node('label',compact?'':this.t(label)),input=node('select');input.setAttribute('aria-label',this.t(label));input.dataset.buildField=field;
  input.onchange=()=>{this.draft[field]=input.value;this.draft.testIdentifiers=[];if(field==='destinationID'){this.selectedViewerDevice=this.simulatorDevice()?.toLowerCase()??null;this.runDestinationOverridden=true;this.resourceLoadedAt=0;void this.loadResources();}if(field==='scheme'){
   this.revision++;this.loading=false;this.draft.testTarget=null;this.draft.testPlan='';
   if(this.catalogue)this.catalogue={...this.catalogue,testTargets:[],testPlans:[]};
   void this.load(false);
  }if(field==='testTarget')this.draft.testPlan=this.catalogue?.testTargets?.find(t=>t.name===input.value)?.testPlan??'';this.save();this.updateControls();};row.append(input);return row;
 }
 private targetField(){return this.field('testTarget','build.tests.target',true);}
 private selections(compact=false,targets=false){const fields=node('div','','build-settings-fields');fields.append(this.field('scheme','build.scheme',compact),this.field('destinationID','build.destination',compact));if(targets)fields.append(this.targetField());return fields;}
 private settings(){const box=node('div','','build-settings');box.append(node('h3',this.t('build.environment')),this.selections(),this.progressView(),node('p','','build-catalogue-note muted'),node('p',this.t('build.settings.required'),'build-settings-reason muted'));
  const advanced=node('details');advanced.append(node('summary',this.t('build.moreSettings')),this.field('configuration','build.configuration'));box.append(advanced);
  const refresh=this.button('build.refreshSettings',()=>void this.load(false,true,true),'quiet');refresh.dataset.catalogueRefresh='';box.append(refresh);return box;
 }
 private resourceReason(compact=false){
  const value=this.resources!,platform=value.platform==='ios'?'iOS':value.platform==='tvos'?'tvOS':value.platform;
  const identity=[value.title,platform,value.expectedVersion].filter(Boolean).join(' · ');
  const reason=node('p',this.t('build.resources.short.'+value.status).replace('%@',value.title),'build-resource-reason');
  setTooltip(reason,this.t('build.resources.'+value.status).replace('%@',value.title)+' · '+identity);
  if(compact)return reason;
  const context=node('div','','build-resource-context');context.append(node('p',identity,'muted'),reason);return context;
 }
 private recoveryButton(retry=false){
  const status=this.resources?.status,action=retry?'retry':status==='missing'?'add':status==='stale'?'update':'prepare';
  const button=this.button('build.resources.'+action,()=>void this.restoreResources(),'primary build-resource-restore');button.dataset.resourceRestore='';button.disabled=!this.resources?.canRecover||this.busy;return button;
 }
 /** Resource checks have their own context/platform identity; stale replies cannot repaint another checkout. */
 private async loadResources(force=false){
  if(!this.context||this.resourceLoading&&!force)return;const context=this.context,platform=this.resourcePlatform,identity=key(context);this.resourceLoading=true;
  try{const value=await this.call('resources',{platform});if(identity!==key(this.context)||platform!==this.resourcePlatform)return;if(typeof value?.blocking!=='boolean')return;
   const previous=this.resources,controlsChanged=key([value.blocking,value.status,value.title,value.canRecover,value.expectedVersion])!==key([previous?.blocking,previous?.status,previous?.title,previous?.canRecover,previous?.expectedVersion]);
   const changed=key(value)!==key(previous);this.resources=value;this.resourceError='';this.resourceLoadedAt=Date.now();
   if(changed){
    const field=this.content.contains(document.activeElement)?(document.activeElement as HTMLElement)?.dataset.buildField:undefined;
    if(controlsChanged)this.renderControls();this.renderStatus();this.updateControls();
    if(controlsChanged&&field&&document.activeElement===document.body)this.content.querySelector<HTMLSelectElement>(`[data-build-field="${field}"]:enabled`)?.focus({preventScroll:true});
   }
  }catch(error){if(identity===key(this.context)&&platform===this.resourcePlatform){this.resourceError=this.t('build.resources.checkFailed');this.resourceLoadedAt=Date.now();this.updateControls();}}
  finally{if(identity===key(this.context))this.resourceLoading=false;}
 }
 private async restoreResources(){
  if(!this.context||this.busy||!this.resources?.canRecover||!this.resources.resourceID)return;
  const context=this.context,platform=this.resourcePlatform,resourceID=this.resources.resourceID,fingerprint=key([context,'restoreResources',platform,resourceID]);const requestID=this.requests.get(fingerprint)??crypto.randomUUID();this.requests.set(fingerprint,requestID);this.submitting=true;this.updateControls();
  try{const value=await this.call('restoreResources',{platform,resourceID},{requestID});if(key(context)!==key(this.context))return;this.requests.delete(fingerprint);this.resources=value;this.resourceLoadedAt=0;this.renderControls();this.renderStatus();await this.refresh();}
  catch(error){if(key(context)===key(this.context))this.resourceError=error instanceof Error?error.message:this.t('build.resources.recoveryFailed');}
  finally{if(key(context)===key(this.context)){this.submitting=false;this.updateControls();}}
 }
 private async call(operation:string,parameters:BuildDraft|Record<string,unknown>={},extra:Record<string,string>={}){return this.tool('panel_build_control',{context:this.context,operation,parameters:Object.hasOwn(parameters,'backend')?{...parameters,developerDirectory:this.developerDirectory}:parameters,requestID:'',activityID:'',productID:'',...extra});}
 private async load(restore:boolean,discover=true,force=false){
  if(this.loading)return;
  if(!this.context)return;const context=this.context,revision=++this.revision;this.loading=true;this.catalogueProgress={phase:'checking',completed:0,total:0,startedAt:new Date().toISOString()};this.updateControls();
  try{
   if(force)await this.call('refresh');
   const value=await this.call('get');if(revision!==this.revision||key(context)!==key(this.context))return;if(restore||value.developerDirectory!==this.developerDirectory){this.draft=value.draft;}this.developerDirectory=value.developerDirectory??'';if(value.configuration&&value.draft.scheme===this.draft.scheme){this.catalogue=value.configuration.value;this.loadedAt=value.configuration.loadedAt;this.updateControls();}if(!discover)return;
   const testsScope=true;const scheme=this.draft.scheme,query=await this.tool('start_build_configuration',{context,scheme,includeTestPlans:testsScope});let result=query;const deadline=performance.now()+130000;
   while(result.status==='pending'){if(result.progress){this.catalogueProgress=result.progress;this.updateControls();}if(revision!==this.revision||scheme!==this.draft.scheme)return;if(performance.now()>deadline)throw new Error(this.t('build.error.catalogueTimeout'));await new Promise(resolve=>setTimeout(resolve,500));result=await this.tool('get_build_configuration_state',{queryID:query.queryID});}
   if(revision!==this.revision||key(context)!==key(this.context)||scheme!==this.draft.scheme)return;
   if(result.status!=='ready'||key(result.result.context)!==key(context))throw new Error(result.message??this.t('stale'));
   this.catalogue=result.result.cli;this.loadedAt=Date.now();if(testsScope&&this.draft.testPlan&&!this.catalogue!.testPlans.includes(this.draft.testPlan)){this.draft.testPlan='';this.draft.testIdentifiers=[];}this.workspaces=result.result.xcode?.workspaces??{};
   if(!this.catalogue!.schemes.includes(this.draft.scheme))this.draft.scheme='';if(!this.catalogue!.destinations.some(d=>d.id===this.draft.destinationID))this.draft.destinationID='';if(!this.catalogue!.configurations.includes(this.draft.configuration))this.draft.configuration=this.catalogue!.configurations.includes('Debug')?'Debug':'';
   if(!this.catalogue?.testTargets?.some(t=>t.name===this.draft.testTarget))this.draft.testTarget=this.catalogue?.testTargets?.[0]?.name??null;this.draft.testPlan=this.catalogue?.testTargets?.find(t=>t.name===this.draft.testTarget)?.testPlan??'';this.error='';this.save();
  }catch(error){if(revision===this.revision)this.error=error instanceof Error?error.message:this.t('error');}
  finally{if(revision===this.revision){this.loading=false;this.catalogueProgress=null;this.updateControls();}}
 }
 private save(){clearTimeout(this.saveTimer);const context=this.context,draft=structuredClone(this.draft);this.saveTimer=setTimeout(()=>{if(key(context)!==key(this.context))return;void this.call('save',draft).catch(error=>{this.error=String(error);this.updateControls();});},150);}
 private async execute(action:string){
  if(this.busy||this.resources?.blocking||!this.context||!(action==='tests'?this.testsCompatible:action==='run'?this.runCompatible:this.compatible))return;
  this.submitting=true;this.error='';this.updateControls();const context=this.context,parameters={...structuredClone(this.draft),platform:this.resourcePlatform},confirmed=this.draft.backend==='xcodeMCP'&&this.xcodeConfirmed;parameters.backend='cli';parameters.workspaceTab='';if(action==='tests'){parameters.testIdentifiers=[];}else{parameters.testTarget=null;parameters.testPlan='';parameters.testIdentifiers=[];}
  const submitted=action==='run'?{...parameters,destinationID:this.runDestinationID}:parameters;
  const fingerprint=key([context,action,submitted]);const requestID=this.requests.get(fingerprint)??crypto.randomUUID();this.requests.set(fingerprint,requestID);
  try{clearTimeout(this.saveTimer);await this.call('save',parameters);if(key(context)!==key(this.context))return;await this.call(action,{...submitted,simulatorConfirmed:confirmed},{requestID});this.requests.delete(fingerprint);if(key(context)===key(this.context)&&action!=='catalogue')this.close();await this.refresh();}
  catch(error){const code=(error as {code?:string}).code;if(code&&!['unavailable','unknown'].includes(code))this.requests.delete(fingerprint);this.error=error instanceof Error?error.message:this.t('error');}
  finally{this.submitting=false;this.updateControls();}
 }
 private open(kind:string,anchor:HTMLElement){
  this.popupKind=kind;this.anchor=anchor;this.popup.replaceChildren();const header=node('div','','build-popover-header');header.append(node('h3',this.t(kind==='tests'?'build.tab.tests':kind==='products'?'build.chooseProduct':'build.parameters.title')),this.button('close',()=>this.close(),'quiet'));this.popup.append(header);
  if(['tests','settings','execute'].includes(kind))void this.load(false);
  if(kind==='products'){this.popup.append(node('p',this.t('build.product.explanation'),'muted'));const record=this.current;for(const product of record?.products??[])this.popup.append(this.button(product.name,()=>{void this.call('product',{}, {activityID:record!.id,productID:product.path}).then(()=>{this.close();return this.refresh();}).catch(error=>{this.error=String(error);this.updateControls();});}));}
  else{
   this.popup.append(this.settings());
   if(kind==='tests')this.popup.append(this.testPicker());
   else if(kind==='execute')this.popup.append(this.actionButton(this.action,true));
   else{
    this.popup.append(this.actionButton('run',true,false));
    if(this.mode==='extended')this.popup.append(this.actionButton('build'));
   }
  }
  this.updateControls();if(!this.popup.matches(':popover-open'))this.popup.showPopover();const rect=anchor.getBoundingClientRect(),width=Math.min(420,innerWidth-24);this.popup.style.width=width+'px';this.popup.style.left=Math.max(12,Math.min(rect.left,innerWidth-width-12))+'px';this.popup.style.top=Math.max(12,Math.min(rect.bottom+8,innerHeight-this.popup.offsetHeight-12))+'px';
  this.popup.querySelector<HTMLElement>(kind==='tests'&&this.compatible?'input[type=search]':kind==='products'?'button:not(.quiet)':'select')?.focus();
 }
 private close(){if(this.popup.matches(':popover-open'))this.popup.hidePopover();this.popupKind='';}
 private testPicker(){const box=node('div','','build-test-picker');box.append(node('h3',this.t('build.tests.target')),this.targetField(),node('p',this.t('build.tests.noTargets'),'build-target-note muted'));return box;}
 /** Each surface shows the same completed steps; elapsed time never changes the fill. */
 private progressView(){const box=node('div','','build-catalogue-progress');const row=node('div','','build-phase');row.append(node('span','','build-catalogue-label'),node('span','','build-catalogue-counter'),node('time'));const bar=node('div','','build-progress');bar.setAttribute('role','progressbar');bar.setAttribute('aria-label',this.t('build.catalogue.progress.label'));bar.append(node('div','','build-progress-fill'));box.append(row,bar);return box;}
 private updateControls(){
  this.content.hidden=this.showsResourceActivity||this.mode!=='extended'&&!!this.current;this.host.dataset.working=String(!!this.current);
  for(const root of [this.host,this.popup]){
   root.querySelectorAll<HTMLButtonElement>('[data-resource-restore]').forEach(b=>b.disabled=!this.resources?.canRecover||this.busy);
   for(const input of Array.from(root.querySelectorAll<HTMLSelectElement>('select[data-build-field]'))){const field=input.dataset.buildField as keyof BuildDraft;const choices:({id:string;name:string}|string)[]=field==='scheme'?this.catalogue?.schemes??[]:field==='destinationID'?this.catalogue?.destinations??[]:field==='configuration'?this.catalogue?.configurations??[]:(this.catalogue?.testTargets??[]).map(t=>({id:t.name,name:t.name}));
    const placeholder=field==='testTarget'&&!choices.length&&!this.loading?'build.tests.noTargets.short':'build.choose';
    const signature=key([placeholder,choices]);if(input.dataset.choices!==signature){input.replaceChildren(new Option(this.t(placeholder),''),...choices.map(c=>typeof c==='string'?new Option(c,c):new Option(c.name,c.id)));input.dataset.choices=signature;}
    input.value=String(field==='destinationID'&&this.action==='run'?this.runDestinationID:this.draft[field]??'');input.disabled=this.busy||!choices.length;setTooltip(input, input.selectedOptions[0]?.text??'');
   }
   root.querySelectorAll<HTMLButtonElement>('[data-build-action]').forEach(b=>b.disabled=this.busy||!!this.resources?.blocking||!this.context||b.dataset.buildAction==='tests'&&!this.testsCompatible);
   root.querySelectorAll<HTMLButtonElement>('[data-catalogue-refresh]').forEach(b=>b.disabled=this.loading||this.busy);
   root.querySelectorAll<HTMLElement>('.build-target-note').forEach(n=>n.hidden=this.loading||!!this.catalogue?.testTargets?.length);
   const summary=root.querySelector<HTMLElement>('[data-parameters]');if(summary){
    const destination=this.action==='run'?this.runDestinationID:this.draft.destinationID||this.runDestinationID;
    const label=summary.querySelector<HTMLElement>('.build-parameter-value')!;
    label.textContent=(this.draft.scheme||this.t('build.chooseScheme'))+' · '+(this.catalogue?.destinations.find(d=>d.id===destination)?.name??this.t('build.chooseDevice'));
    setTooltip(summary,label.textContent,label);
   }
   root.querySelectorAll<HTMLElement>('.build-settings-reason').forEach(n=>{n.hidden=this.action==='run'?this.runCompatible:this.compatible;});
   root.querySelectorAll<HTMLElement>('.build-catalogue-note').forEach(n=>n.hidden=true);
   root.querySelectorAll<HTMLElement>('.build-catalogue-progress').forEach(box=>{box.hidden=!this.loading;const value=this.catalogueProgress;if(!value)return;box.querySelector('.build-catalogue-label')!.textContent=this.t('build.catalogue.progress.'+value.phase);box.querySelector('.build-catalogue-counter')!.textContent=value.total?Math.min(value.completed+1,value.total)+'/'+value.total:'';box.querySelector('time')!.dateTime=value.startedAt;const bar=box.querySelector<HTMLElement>('.build-progress')!;bar.setAttribute('aria-valuenow',String(value.completed));bar.setAttribute('aria-valuemax',String(value.total||1));bar.firstElementChild!.setAttribute('style','transform:scaleX('+(value.total?value.completed/value.total:0)+')');});
  }
  this.issue.textContent=this.resourceError||this.error;this.issue.hidden=!(this.resourceError||this.error);this.tick();
 }
 private renderResourceActivity(){
  const state=this.resources!,activity=state.activity;this.catalogueStatus=false;
  const progressHeader=node('div','','build-resource-progress');
  if(this.resourcePending)progressHeader.append(node('p',this.t(activity?.status==='queued'?'build.resources.queued':'build.resources.restoring'),'build-work-identity'));
  const row=node('div','','build-phase');row.append(node('span',state.title||this.t('build.resources.verifying')));if(activity){const time=node('time');time.dataset.resourceTime='';row.append(time);}progressHeader.append(row);
  if(this.resourcePending){const progress=node('div','','build-progress');progress.setAttribute('role','progressbar');progress.setAttribute('aria-label',this.t('build.resources.restoring'));progressHeader.append(progress);}
  this.status.append(progressHeader);
  if(!this.resourcePending){const reason=node('p',this.t('build.resources.recoveryFailed'),'build-resource-failure');setTooltip(reason,activity?.error);this.status.append(reason);}
  const controls=node('div','','build-resource-actions');
  if(activity?.canCancel){
   const cancel=this.button('build.resources.stop',()=>void this.tool('cancel_local_task',{taskID:activity.id}).then(()=>this.loadResources(true)).catch(()=>{this.resourceError=this.t('error');this.updateControls();}));
   cancel.dataset.resourceCancel='';controls.append(cancel);
  }else if(!this.resourcePending)controls.append(this.recoveryButton(true));
  if(activity)controls.append(this.button('build.resources.log',()=>this.taskDetails(activity.id)));
  this.status.append(controls);this.tick();
 }
 private async recover(record:BuildRecord,release=false){
  if(this.recoveryRequests.has(record.id))return;
  const captured=key(this.context),hadFocus=this.status.contains(document.activeElement);this.recoveryRequests.add(record.id);this.renderStatus();
  try{await this.call(release?'releaseUnknown':'checkUnknown',release?{confirmed:true}:{},{activityID:record.id});if(captured===key(this.context)){this.confirmingReleaseID=null;this.error='';await this.refresh();}}
  catch(error){if(captured===key(this.context))this.error=error instanceof Error?error.message:this.t('error');}
  finally{this.recoveryRequests.delete(record.id);this.renderStatus();this.updateControls();if(hadFocus&&captured===key(this.context)&&document.activeElement===document.body)this.status.querySelector<HTMLButtonElement>('[data-xcode-check],button')?.focus();}
 }
 private recovery(record:BuildRecord){
  const box=node('div','','build-recovery');
  box.append(node('p',this.t(record.queueReleased?'build.recovery.released':'build.recovery.held'),'muted'));
  if(record.queueReleased){box.append(this.button('build.recovery.dismiss',()=>this.resultOpened(record.id),'quiet'));return box;}
  const checking=record.xcodeCheckInProgress||this.recoveryRequests.has(record.id);
  if(record.xcodeRecovery){box.append(node('p',this.t('build.recovery.'+record.xcodeRecovery.state),'muted'));if(record.xcodeRecovery.state==='unavailable'&&record.xcodeRecovery.message)box.append(node('p',record.xcodeRecovery.message,'build-recovery-detail muted'));}
  const check=this.button(checking?'build.recovery.checking':'build.recovery.check',()=>void this.recover(record),'quiet');check.disabled=!!checking;check.dataset.xcodeCheck='';box.append(check);
  if(record.xcodeRecovery?.state==='unavailable'){
   if(this.confirmingReleaseID===record.id){box.append(node('p',this.t('build.recovery.release.help'),'muted'));const confirm=this.button('build.recovery.release.confirm',()=>void this.recover(record,true),'quiet');confirm.disabled=!!checking;confirm.dataset.xcodeReleaseConfirm='';box.append(confirm,this.button('build.recovery.release.cancel',()=>{this.confirmingReleaseID=null;this.renderStatus();this.status.querySelector<HTMLButtonElement>('[data-xcode-release]')?.focus();},'quiet'));}
   else{const release=this.button('build.recovery.release',()=>{this.confirmingReleaseID=record.id;this.renderStatus();this.status.querySelector<HTMLButtonElement>('[data-xcode-release-confirm]')?.focus();},'quiet');release.disabled=!!checking;release.dataset.xcodeRelease='';box.append(release);}
  }
  return box;
 }
 private renderStatus(){
  this.status.replaceChildren();this.status.classList.toggle('build-resource-activity',this.showsResourceActivity);
  this.status.dataset.resourceFailed=String(this.resourceFailure);this.status.dataset.failed='false';
  this.status.hidden=false;this.status.onclick=null;this.status.onkeydown=null;this.status.removeAttribute('role');this.status.removeAttribute('tabindex');
  if(this.showsResourceActivity){this.renderResourceActivity();return;}
  const record=this.current;this.status.hidden=!record;if(!record)return;
  const left=node('div','','build-work-progress'),right=node('div','','build-work-actions');
  const count=record.selectedTestCount??record.parameters.testCount;
  const identity=[this.t(record.actionKey??'build.action.build'),record.parameters.scheme,record.parameters.operation==='test'&&count!=null?this.t('build.workflow.methods').replace('%d',String(count)):null].filter(Boolean).join(' · ');
  const context=[record.context.sha?.slice(0,7),record.source,record.queuePosition!=null?this.t('build.workflow.queuePosition').replace('%d',String(record.queuePosition)):record.workflowPendingCount?this.t('build.workflow.pending').replace('%d',String(record.workflowPendingCount)):null].filter(Boolean).join(' · ');
  const title=node('p',identity,'build-work-identity');setTooltip(title, identity);left.append(title);
  if(context){const metadata=node('p',context,'build-work-context');setTooltip(metadata, context);left.append(metadata);}
  const phase=node('p',this.t(record.errorCode?'build.error.'+record.errorCode:record.phase),'build-work-phase');setTooltip(phase, phase.textContent??'');left.append(phase);if(record.runDiagnostic?.message)left.append(node('p',this.t('build.diagnostic.source')+record.runDiagnostic.message,'build-run-detail muted'));
  const bar=node('div','','build-progress');bar.setAttribute('role','progressbar');bar.setAttribute('aria-label',this.t('build.progress'));const value=record.progressFraction;
  if(value!=null){bar.setAttribute('aria-valuenow',String(Math.round(value*100)));const fill=node('div','','build-progress-fill');fill.style.transform='scaleX('+value+')';bar.append(fill);}else if(pending(record)){bar.classList.add('indeterminate');bar.setAttribute('aria-valuetext',this.t('build.progress.active'));bar.append(node('div','','build-progress-fill'));}
  if(record.status==='unknown')left.append(node('p',record.completedStages?this.t('build.progress.confirmedStages').replace('%d',String(record.completedStages)):this.t('build.progress.noStages'),'muted build-confirmed-progress'));else left.append(bar);
  if(record.status==='unknown'&&record.parameters.backend==='xcodeMCP')right.append(this.recovery(record));
  if(record.verificationSummary&&!pending(record)){
   const coverage=record.verificationSummary.caseCoverage,summary=node('span',this.t(coverage==='unknown'?'build.workflow.casesUnknown':coverage==='incomplete'?'build.workflow.casesIncomplete':'build.workflow.casesComplete'),'build-case-coverage');setTooltip(summary, summary.textContent??'');right.append(summary);
  }else{const time=node('time');right.append(time);}
  if(pending(record)&&record.stage==='products'&&(record.products?.length??0)>1)right.append(this.button('build.chooseProduct',b=>this.open('products',b),'quiet'));
  if(record.canCancel){const cancel=this.button(record.parameters.backend==='xcodeMCP'&&record.xcodeRequestID?'build.stop.request':'build.stop',()=>void this.tool('cancel_build_activity',{activityID:record.id}).then(()=>this.refresh()).catch(error=>{this.error=String(error);this.updateControls();}),'quiet');cancel.dataset.buildCancel='';cancel.addEventListener('click',e=>e.stopPropagation());right.append(cancel);}
  else{right.append(this.button('build.output',()=>this.details(record.id),'quiet'));if(record.status!=='unknown')right.append(this.button('build.recovery.dismiss',()=>this.resultOpened(record.id),'quiet'));}
  this.status.dataset.failed=String(['failed','interrupted','unknown'].includes(record.status));this.status.append(left,right);this.tick();
 }
 tick(){const resourceTime=this.status.querySelector<HTMLTimeElement>('[data-resource-time]');if(resourceTime&&this.resources?.activity){const a=this.resources.activity,seconds=Math.max(0,Math.floor(((a.finishedAt??Date.now())-a.startedAt)/1000));resourceTime.textContent=String(Math.floor(seconds/60)).padStart(2,'0')+':'+String(seconds%60).padStart(2,'0');}for(const root of [this.host,this.popup])for(const time of Array.from(root.querySelectorAll<HTMLTimeElement>('.build-catalogue-progress time'))){const seconds=Math.max(0,Math.floor((Date.now()-Date.parse(time.dateTime))/1000));if(Number.isFinite(seconds))time.textContent=String(Math.floor(seconds/60)).padStart(2,'0')+':'+String(seconds%60).padStart(2,'0');}const record=this.catalogueStatus?undefined:this.current,time=this.status.querySelector('time');if(!time||!record)return;const seconds=Math.max(0,Math.floor(((record.finishedAt?Date.parse(record.finishedAt):Date.now())-Date.parse(record.startedAt??record.createdAt))/1000));const value=String(Math.floor(seconds/60)).padStart(2,'0')+':'+String(seconds%60).padStart(2,'0');if(time.textContent!==value)time.textContent=value;}
}
