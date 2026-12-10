import {element,button,surface,setTooltip} from './ui-kit';
import {PanelFeedback,PanelTaskFeedback,type PanelLifecycle,type TaskNotice} from './panel-feedback';
import {remoteBranchPicker} from './ci-branch-picker';
import {WorkPanel,type WorkSnapshot} from './work-panel';
// Shared appearance is private presentation metadata; task and workspace identities stay stable.
import {BuildPanel,type BuildRecord,type BuildDraft} from './build-panel';
import {AppearanceState,isRetro,type CodexAppearance,type AppearanceSnapshot} from './appearance';
import {AppearancePicker} from './appearance-picker';
import {MCPPanelTransport} from './mcp-panel-transport';
import {ToolFailure} from './panel-transport';
import {OpenCodePanelTransport,type OpenCodePanelHost} from './open-code-panel-transport';
import {panelIsHidden,setPanelHostVisible} from './panel-visibility';
import {afterRetroPointerRelease,cancelRetroInteractions,installRetroInteractions,fadePopup,RetroScrollbar} from './retro-interactions';
import {installTooltips} from './tooltip';
import {BranchSwitchPanel,type BranchOperation} from './branch-switch';
import {PanelChrome,type BranchChoice} from './panel-chrome';
import {MimicAbout,type MimicDelivery} from './about';
import {SimulatorPanel,type Frame,type SimulatorState,type SimulatorActivity,type SimulatorSession} from './simulator';
// Created by Василий Маслов on 04.10.2026.
import { App, applyDocumentTheme, applyHostStyleVariables } from '@modelcontextprotocol/ext-apps';
import { OpenAIExtensions } from '@openai/mcp-extensions/app';
import ru from './ru.json';
import designTokens from '../Sources/MimicCore/Resources/panel-design-tokens.json';
import {tools,defaultFavorites,toolRoles,toolSymbols,toolForRole,validateFavorites,toolTask,elapsed,statusSymbols,type ToolID,type ToolsPreferences} from './tools';
import {renderCISetup,renderCIConnections,renderCompactRuns,middleText,ciIdentity,ciActive,type CICompactSummary,type CIConnections} from './ci-compact';
import {PanelCIView,type CIInspection} from './ci-details';
import {CIRepairDelivery,renderRepairCompact,type CIRepairState} from './ci-repair';
import {ProfilePanel,type CustomPanel} from './profile-panel';
import {ServiceToolPanel,type ServiceCatalog} from './service-tool';
import {catalog,standard,validate,change,remove,add,move,resize,replace,compact,type Block,type Layout} from './layout';
import {applyRemoteDefaults} from './remote-parameters';
import {PrivateTerminal,TerminalSelection} from './terminal';
import {BootstrapTerminalPlaceholder} from './bootstrap-terminal-placeholder';
import {CardDragController,isBlockControl} from './drag-controller';
import {CleanupCard,type CleanupTool,type CleanupState} from './cleanup-card';
import {AIUsageCard,type AIUsageSnapshot} from './ai-usage';
import {MacroPreviewPanel,type MacroPreviewSnapshot} from './macro-preview';

type Context={checkoutId:string;branch:string;sha:string;xcode:string;appleTarget:unknown;profileID:string|null;profileRevision:string|null};
type Action={id:string;title:string;presentation:string;remote:boolean;parameters:{id:string;title:string;kind:string;defaultValue:string;choices?:string[];required:boolean;visibleWhen?:Record<string,string>}[]};
/** Wire object order is unspecified; identity and idempotency fingerprints must be canonical. */
function stableJSON(value:unknown):string{return JSON.stringify(value,(_key,item)=>item&&typeof item==='object'&&!Array.isArray(item)?Object.fromEntries(Object.keys(item).sort().map(key=>[key,item[key]])):item)??'';}
const actionValues=new Map<string,Record<string,string>>();
const remoteFields=new Map<string,Record<string,{defaultValue:string;choices:string[]}>>();
type LocalTask={id:string;cleanupPhase?:string;panelResult?:unknown;toolID?:ToolID|null;isPreview?:boolean;actionID?:string;title:string;status:string;createdAt:string;context:Context;diagnosticAvailable:boolean;terminalAvailable?:boolean;canCancel:boolean;needsInput?:boolean;progress?:string|null;startedAt?:string|null;finishedAt?:string|null;error?:string|null;bootstrap?:{platform:'ios'|'tvos';phase:string;fraction:number;resolvedSteps?:number;totalSteps?:number;canRepeat?:boolean;stages?:string[];currentStage?:string|null;completedStages?:string[]}};
type Build=LocalTask&{actionKey?:string;tracking:string;phase:string;source:string;duration?:number;destinationName?:string|null;errorCode?:string|null;parameters:{operation:string;backend:string;scheme:string;configuration:string;destinationID:string;workspaceTab:string;testPlan?:string;testIdentifiers?:string[];testTarget?:string};errorCount?:number;warningCount?:number};
type Run={id:string;actionID?:string;branch:string;plan:string;status:string;createdAt:string;updatedAt?:string;error?:string;jenkinsURL?:string;jenkinsQueueURL?:string;gitlabURL?:string;allureURL?:string;pipelineID?:number;sha?:string;jobs:{name:string;status:string;allowFailure:boolean;url:string}[]};
type HistorySelection={type:'task'|'run'|'build';id:string};
type HistoryItem=(LocalTask&{type:'task'})|(Build&{type:'build'})|(Run&{type:'run'});
type UIBinding={role:string;actionID:string;fields:Record<string,string>};
type UIInterface={version:number;bindings:UIBinding[];toolTitles?:Record<string,string>;generatorTitles?:Record<string,string>;toolDescriptions?:Record<string,string>;toolEffects?:Record<string,string>;generatorDescriptions?:Record<string,string>};
type State={aiUsage?:AIUsageSnapshot|null;profileImport?:{importing:boolean;failed:boolean};cleanup?:CleanupState;ciRepairs?:CIRepairState[];ciConnections?:CIConnections;ciUnconfirmed?:{actionID:string;parameters:Record<string,string>}[];lifecycle?:PanelLifecycle;ciScopeID?:string|null;ciLoading?:boolean;ciAccount?:string|null;ciConfigured?:boolean;buildCardActivityID?:string|null;serviceTools?:ServiceCatalog[];customPanels?:CustomPanel[];work?:WorkSnapshot;delivery?:MimicDelivery;appearance?:unknown;codexAppearance?:unknown;branchRebase?:boolean;branchSwitch?:BranchOperation|null;checkoutLocked?:boolean;toolsPreferences?:ToolsPreferences;ciSummaries?:CICompactSummary[];ciSummary?:CICompactSummary|null;notices?:TaskNotice[];layout?:Layout;workspace?:{simulatorView?:{deviceID?:string|null;compact:boolean};toolSelection?:ToolID|null;toolGenerator?:'ui'|'module'|'feature'|null;expanded?:Block;selection?:string;drafts?:Record<string,Record<string,string>>};needsBinding?:boolean;queue?:LocalTask[];interface?:UIInterface|null;simulator?:SimulatorState;context:Context|null;actions:Action[];tasks:LocalTask[];builds?:Build[];runs:Run[];jenkinsConfigured:boolean;progress?:string};
type MacroPilotState={profileID:string;checkout:string;branch:string;snapshot:MacroPreviewSnapshot};
type MacroPanelState=State&{macroPreview?:MacroPreviewSnapshot;macroPilot?:MacroPilotState};
type Diagnostic={task:LocalTask;text:string;truncated:boolean;outputUnavailable:boolean;analysisPrompt:string};
const t=(key:string)=>(ru as Record<string,string>)[key]??key;
const panelAbout=new MimicAbout(t);
const shell=document.querySelector<HTMLElement>('#app')!;
const root=document.createElement('div');
const simulatorHost=document.createElement('section');
simulatorHost.className='card simulator';
const header=document.createElement('header');
header.append(element('h1',t('title')),button(t('refresh'),()=>void refresh(true),false,'quiet'));
shell.append(header,root);
const openCode=(window as Window & {mimicOpenCode?:OpenCodePanelHost}).mimicOpenCode;
simulatorHost.dataset.openCode=String(!!openCode);
const app=new App({name:'Mimic',version:'1.2.0'},{});
const extensions=new OpenAIExtensions(app);
const transport=openCode?new OpenCodePanelTransport(openCode,t('connecting'),t('opencode.deliveryUnknown')):new MCPPanelTransport(app,extensions,t('error'));
const canSend=()=>!!(openCode||extensions.message);
const preview=new URL(location.href).searchParams.get('preview')==='1';
const simulatorDeveloperControls=preview&&new URL(location.href).searchParams.has('simDeveloper');
let state:MacroPanelState|null=null, selection:HistorySelection|null=null;
const feedback=new PanelFeedback(),taskFeedback=new PanelTaskFeedback();
let errorOrigin:HTMLElement|null=null;
let busy=false, stale=false, branches:string[]=[], selectedBranch='', branchQuery='', plan='SMOKE';
let diagnostic:Diagnostic|null=null, fragment='', comment='', notice='';
const diagnosticDelivery=new WeakMap<Diagnostic,{stage:'pending'|'error'|'unknown'|'sent';message:string}>();
let diagnosticSending:Diagnostic|null=null;
let diagnosticSource:'history'|'bootstrap'='history';
const pendingIDs=new Map<string,string>();
function status(value:string){return element('span',t(value),'status '+value);}
function date(value:string){return new Date(value).toLocaleString('ru-RU',{day:'2-digit',month:'short',hour:'2-digit',minute:'2-digit'});}
function link(label:string,url?:string){if(!url)return null;try{if(new URL(url).protocol!=='https:')return null;}catch{return null;}const a=element('a',label);a.href=url;a.target='_blank';a.rel='noopener noreferrer';a.onclick=event=>{if(!preview){event.preventDefault();void transport.openLink(url).catch(showError);}};return a;}
const card=surface;
function showError(value:unknown,origin=document.activeElement){
 errorOrigin=origin instanceof HTMLElement?origin:null;
 feedback.set(value instanceof Error?value.message:t('panel.feedback.error'),value instanceof ToolFailure?value.code:'action',stableJSON(state?.context),state?.lifecycle);
 render();
}
async function tool(name:string,args:Record<string,unknown>={}):Promise<any>{return preview?fixtureTool(name,args):transport.call(name,args);}
function releaseRejectedRequest(key:string,error:unknown){if(error instanceof ToolFailure&&!['unavailable','unknown'].includes(error.code))pendingIDs.delete(key);}
let panelRevision='',revisionPolling=true,refreshingState=false,openCodeAttached=false;
async function initializeOpenCode(){const next=await tool('open_panel');openCodeAttached=!!next.context;return next as State;}
async function requestBinding(){
 if(openCode){accept(await initializeOpenCode());render();return;}
 if(!preview)await transport.sendMessage(t('binding.prompt'));
 notice=t('sent');
}
async function refresh(recheckTools=false,poll=false){
 if(refreshingState)return;refreshingState=true;
 try{
  let next:State|undefined;
  if(openCode&&!openCodeAttached)next=await initializeOpenCode();
  if(poll&&!preview&&revisionPolling){
   try{const result=await tool('panel_poll_state',{afterRevision:panelRevision});panelRevision=result.revision;if(!result.changed){feedback.accept(stableJSON(state?.context),state?.lifecycle);stale=false;render();return;}next=result.state;}
   catch{
    // Older helpers and hosts may reject an unknown app-only tool before returning a typed failure.
    // Disable revision polling only after the compatible read actually succeeds.
    next=await tool('get_state') as State;revisionPolling=false;panelRevision='';
   }
  }
  next??=await tool('get_state') as State;
  if(recheckTools){toolConfigurationRevision++;toolConfigurations.clear();}
  accept(next);stale=false;render();
 }catch{stale=true;render();}finally{refreshingState=false;scheduleStatePoll();}
}

function accept(next:State){if(!next||!Array.isArray(next.tasks)||!Array.isArray(next.runs))return;feedback.accept(stableJSON(next.context),next.lifecycle);const old=stableJSON(state?.context),oldCheckout=state?.context?.checkoutId,oldInstance=state?.lifecycle?.instanceID;
 if(next.aiUsage===undefined&&oldInstance===next.lifecycle?.instanceID&&state?.aiUsage&&next.layout?.rows.some(row=>row.slots.includes('ai')))next={...next,aiUsage:state.aiUsage};
 state=next;for(const [id,view]of serviceViews)if(!next.serviceTools?.some(p=>p.block===id)||old!==stableJSON(next.context)){view.dispose();serviceViews.delete(id);}for(const [id,view]of customPanelViews)if(!next.customPanels?.some(p=>p.block===id)||old!==stableJSON(next.context)){view.dispose();customPanelViews.delete(id);}if(oldInstance!==next.lifecycle?.instanceID)simulatorPanel.invalidate();for(const id of actionValues.keys())if(!next.actions.some(a=>a.id===id))actionValues.delete(id);updateSimulator();if(!selectedBranch)selectedBranch=next.context?.branch??'';if(old!==stableJSON(next.context)){notice='';if(oldCheckout!==next.context?.checkoutId){if(oldCheckout){watchedSimulatorID=null;compactSimulatorWatching=false;}bootstrapTerminalTask=null;bootstrapFailedAttempt=null;void bootstrapTerminal?.detach();}bootstrapLaunchError='';if(diagnosticSource==='bootstrap')diagnostic=null;remoteFields.clear();buildCatalogue=null;buildValues.simulatorConfirmed='false';buildValues.workspaceTab='';buildValues.destinationID='';previews.clear();branches=[];selectedBranch=next.context?.branch??'';simulatorPanel.invalidate();void syncContext();}if(selection?.type==='task'&&!next.tasks.some(x=>x.id===selection?.id))selection=null;if(selection?.type==='run'&&!next.runs.some(x=>x.id===selection?.id))selection=null;if(selection?.type==='build'&&!next.builds?.some(x=>x.id===selection?.id))selection=null;
 taskFeedback.accept(stableJSON([next.context?.checkoutId,next.lifecycle?.instanceID]),next.notices,[
  ...next.tasks,...(next.builds??[]).map(item=>({...item,title:item.title??t(item.actionKey??'build.action.build')})),
  ...next.runs.map(item=>({...item,title:item.branch}))
 ],t);
}
async function perform(operation:()=>Promise<void>){
 if(busy)return;
 const captured=stableJSON(state?.context),previous=feedback.currentFailure(),origin=document.activeElement;
 busy=true;notice='';render();
 try{await operation();feedback.clear(previous);}
 catch(error){if(captured===stableJSON(state?.context))showError(error,origin);}
 finally{busy=false;render();}
}
function selectItem(type:HistorySelection['type'],id:string,scroll=true){
 selection={type,id};historyOpen=true;diagnostic=null;diagnosticSource='history';
 scheduleWorkspace();notice='';render();
 if(scroll)historyRows.get(historyKey({type,id}))?.button.scrollIntoView({block:'nearest'});
 if(type==='build')buildPanel.resultOpened(id);
 void syncContext();
}
async function syncContext(){if(!state||preview||openCode)return;const selected=selection?.type==='build'?state.builds?.find(x=>x.id===selection?.id):selection?.type==='task'?state.tasks.find(x=>x.id===selection?.id):selection?.type==='run'?state.runs.find(x=>x.id===selection?.id):undefined;const metadata={context:state.context,selection:selection?{type:selection.type,id:selection.id,status:selected?.status}:null};try{if(extensions.modelContext)await extensions.modelContext.update({structuredContent:metadata});else await app.updateModelContext({structuredContent:metadata});}catch{/* Older clients can still use tools; selection never sends diagnostics. */}}
function cleanFragment(value:string,limit:number){const cleaned=value.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g,'').replace(/\b(glpat-[\w-]+|gh[pousr]_[\w]+|sk-[\w-]{12,}|eyJ[\w-]+\.[\w-]+\.[\w-]+)\b/g,'[REDACTED]').replace(/((?:proxy-)?authorization\s*[:=]\s*)[^\n]+/gi,'$1[REDACTED]').replace(/(\b[\w]*(?:TOKEN|PASSWORD|PASSWD|SECRET|API[_-]?KEY)\b["']?\s*[:=]\s*)(?:"[^"\n]*"|'[^'\n]*'|[^\s&,;\n]+)/gi,'$1[REDACTED]');const bytes=new TextEncoder().encode(cleaned);let start=Math.max(0,bytes.length-limit);while(start<bytes.length&&(bytes[start]&0xc0)===0x80)start++;return new TextDecoder().decode(bytes.slice(start));}
function requestID(key:string){let id=pendingIDs.get(key);if(!id){id=crypto.randomUUID();pendingIDs.set(key,id);}return id;}
async function runAction(action:Action,preserveView=false,onRequest?:(id:string)=>void){const family=toolForAction(action),current=family?currentToolTask(family):undefined;if(family&&toolBusy(family))return;await perform(async()=>{const parameters=actionValues.get(action.id)??{};const key=stableJSON([action.id,parameters,state?.context]),id=requestID(key);onRequest?.(id);try{const result=await tool(action.remote?'run_remote_action':family?'panel_run_tool':'run_local_action',{actionID:action.id,parameters,context:state?.context,requestID:id});pendingIDs.delete(key);await refresh();if(!preserveView)selectItem(action.remote?'run':'task',result.id);else await syncContext();}catch(error){releaseRejectedRequest(key,error);throw error;}});}
function uiBinding(role:string){return state?.interface?.version===1?state.interface.bindings.find(x=>x.role===role):undefined;}
function uiAction(role:string){const binding=uiBinding(role);return state?.actions.find(x=>x.id===binding?.actionID);}
function jenkinsCredentialBlocked(){return !!state?.ciConnections?.jenkins.error;}
function revealJenkinsConnection(){
 const connection=ciView.connections.querySelector('details');
 if(connection)connection.open=true;
 connection?.querySelector<HTMLButtonElement>('[data-ci-provider=jenkins] button')?.focus();
}
async function runRole(role:string,fields:Record<string,string>={},preserveView=false,onRequest?:(id:string)=>void){const binding=uiBinding(role),action=uiAction(role);if(!binding||!action)return;
 const values=Object.fromEntries(action.parameters.map(field=>[field.id,field.kind==='branch'&&!field.defaultValue?state?.context?.branch??'':field.defaultValue]));
 for(const [field,value] of Object.entries(fields)){const id=binding.fields[field];if(!id)throw new Error(t('noActions'));values[id]=value;}
 actionValues.set(action.id,values);await runAction(action,preserveView,onRequest);
}
async function local(action:string){const role=action.startsWith('bootstrap_')?'bootstrap':action==='full_cleanup'?'fullCleanup':'derivedDataCleanup';await runRole(role,role==='bootstrap'?{platform:action.endsWith('tvos')?'tvos':'ios',device:'true',match:'true',full:'true',dependencies:'true',uiDependencies:'false',setup:'true'}:{});}
async function reviewRole(role:string){const action=uiAction(role);if(!action)return;await perform(async()=>{const result=await tool('get_action_configuration',{actionID:action.id});if(stableJSON(result.context)!==stableJSON(state?.context))throw new Error(t('stale'));remoteFields.set(action.id,result.fields);if(role==='uiTests'){const id=uiBinding(role)?.fields.plan;if(id&&result.fields[id]?.choices?.includes(result.fields[id].defaultValue))plan=result.fields[id].defaultValue;}});}
async function remote(){await runRole('uiTests',{branch:selectedBranch,plan});}
async function search(){await perform(async()=>{const result=await tool('list_remote_branches',{query:branchQuery});branches=result.branches;if(!branches.includes(selectedBranch))selectedBranch=branches[0]??'';});}
async function analyze(id:string,inline=false){if(diagnostic?.task.id===id&&!['sent','unknown'].includes(diagnosticDelivery.get(diagnostic)?.stage??'')){diagnosticSource=inline?'bootstrap':'history';render();return;}await perform(async()=>{
 if(inline&&bootstrapFailedAttempt?.id===id){diagnostic={task:bootstrapFailedAttempt,text:bootstrapFailedAttempt.error??'',truncated:false,outputUnavailable:true,analysisPrompt:''};diagnosticSource='bootstrap';fragment=diagnostic.text;comment='';return;}
 const captured=stableJSON(state?.context),result=await tool('get_task_diagnostic',{taskID:id}) as Diagnostic;
 if(captured!==stableJSON(state?.context)||!inline&&(selection?.type!=='task'||selection.id!==id))return;
 diagnostic=result;diagnosticSource=inline?'bootstrap':'history';fragment=result.text;comment='';
 });}
async function send(newChat=false){
 const submitted=diagnostic;
 if(!submitted||busy||diagnosticSending||(!canSend()&&!preview)||['sent','unknown'].includes(diagnosticDelivery.get(submitted)?.stage??''))return;
 const numbered=cleanFragment(fragment,64*1024).split('\n').map((line,i)=>`${i+1}: ${line}`).join('\n');
 const message=`${submitted.analysisPrompt.split('<diagnostic-data>')[0]||t('promptIntro')+'\n'+stableJSON(submitted.task)}\n<diagnostic-data>\n${numbered}\n</diagnostic-data>\n<user-comment>\n${cleanFragment(comment,8192)}\n</user-comment>`;
 diagnosticSending=submitted;diagnosticDelivery.set(submitted,{stage:'pending',message:t('diagnostic.pending')});render();
 try{
  if(!preview)await transport.sendMessage(message,newChat);else fixtureSentMessage=message;
  diagnosticDelivery.set(submitted,{stage:'sent',message:t(openCode?'diagnostic.sentOpenCode':'diagnostic.sentCodex')});
 }catch(error){
  diagnosticDelivery.set(submitted,{stage:error instanceof ToolFailure&&error.code==='unknown'?'unknown':'error',message:error instanceof Error?error.message:t('unsupported')});
 }finally{diagnosticSending=null;render();}
}
// MARK: - Persistent configurable workspace
// MARK: - Panel notices
const taskStatus=element('p','','panel-task-notice'),feedbackRow=element('div','','panel-action-feedback');
const feedbackMessage=element('p','','panel-feedback-message');
const feedbackDismiss=button(t('chrome.close'),()=>{
 const origin=errorOrigin;
 feedback.clear();render();
 if(origin?.isConnected&&!origin.matches(':disabled')&&origin.getClientRects().length)origin.focus({preventScroll:true});
 else shell.querySelector<HTMLButtonElement>('.chrome-more:not(:disabled)')?.focus({preventScroll:true});
},false,'quiet panel-feedback-close');
if(preview)root.append(element('p',t('preview'),'panel-preview-status'));
taskStatus.setAttribute('role','status');
feedbackMessage.setAttribute('role','status');
feedbackRow.append(feedbackMessage,feedbackDismiss);

const contextBar=element('div','','context-bar'),contextDetail=element('details'),toolbar=element('div','','panel-toolbar'),catalogHost=element('section','','card block-catalog'),gridHost=element('div','','panel-grid'),historyHost=element('section','','card history-card'),queueHost=element('p','','queue-summary');
const refreshMacroRun=()=>scheduleStatePoll(0);
const macroPreviewPanel=new MacroPreviewPanel(command=>tool('panel_macro_preview',{command}),showError,refreshMacroRun);
const pilotMacroPanel=new MacroPreviewPanel(command=>{
 const pilot=state?.macroPilot;
 if(!pilot)throw new Error('Макросы недоступны в текущем checkout.');
 return tool('panel_macro_preview',{command,profileID:pilot.profileID,checkout:pilot.checkout,branch:pilot.branch});
},showError,refreshMacroRun);
root.append(contextBar,contextDetail,taskStatus,feedbackRow,toolbar,catalogHost,macroPreviewPanel.host,gridHost,queueHost,historyHost);
let selectedTool:ToolID|null=null,toolGenerator:'ui'|'module'|'feature'='ui';
let toolsPreferences:ToolsPreferences={revision:0,favorites:[...defaultFavorites]};
let savedLayout:Layout=standard(),editLayout:Layout|null=null,expanded:Block|null=null,catalogOpen=false,historyOpen=false,settingsOpen=false,workspaceLoaded=false,saveTimer:ReturnType<typeof setTimeout>|undefined;
let layoutOrigin:Layout|null=null;
let layoutConflict=false;
let placementTrigger:HTMLButtonElement|null=null;
const placementCatalog=element('section','','placement-catalog');
placementCatalog.popover='auto';
placementCatalog.setAttribute('role','dialog');
placementCatalog.setAttribute('aria-label',t('layout.catalog.title'));
const placementSearch=element('input');
placementSearch.type='search';
placementSearch.placeholder=t('layout.catalog.search');
placementSearch.setAttribute('aria-label',t('layout.catalog.search'));
const placementResults=element('div','','placement-results retro-native-scroll');
const placementStatus=element('p','','placement-status');
placementStatus.setAttribute('role','status');
const placementViewport=element('div','','placement-viewport');
const placementRail=new RetroScrollbar(placementResults);
placementViewport.append(placementResults,placementRail.rail);
const placementHeading=element('div','','placement-heading');
placementHeading.append(element('h2',t('layout.catalog.title')),button(t('chrome.close'),()=>closePlacementCatalog(),false,'quiet'));
placementCatalog.append(placementHeading,placementSearch,placementViewport,placementStatus,element('p',t('layout.catalog.draft'),'placement-hint'));
root.append(placementCatalog);
placementSearch.addEventListener('input',()=>renderPlacementCatalog());
placementCatalog.addEventListener('toggle',()=>{
 placementTrigger?.setAttribute('aria-expanded',String(placementCatalog.matches(':popover-open')));
});
placementCatalog.addEventListener('keydown',event=>{
 if(event.key!=='Escape'||event.isComposing)return;
 event.preventDefault();event.stopPropagation();closePlacementCatalog();
});
const ciView=new PanelCIView(tool,t,link,analyzeCI,controlCIRepair);
const ciRepairDelivery=new CIRepairDelivery(tool,()=>!preview&&canSend(),prompt=>transport.sendMessage(prompt));
let ciLaunchKind:Block|null=null;
let ciDraftCheckout:string|null=null;
let ciLaunchRun:Run|null=null;
const ciActionKinds=['uiTests','qualityGates','beta'] as const;
const dismissedCIActionRuns=new Map<Block,string>();
function isCIAction(block:Block){return ciActionKinds.some(kind=>kind===block);}
const buildPanel=new BuildPanel(tool,t,refresh,id=>selectItem('build',id),()=>{
 if(!state?.simulator?.visible)return;
 if(expanded!=='simulators')openBlock('simulators',true);
},id=>selectItem('task',id),()=>simulatorPanel.preferredBuildDevice());
const workPanel=new WorkPanel(tool,t,url=>transport.openLink(url),text=>transport.sendMessage(text));
function ciSummaries(){const values=state?.ciSummaries??(state?.ciSummary?[state.ciSummary]:[]);const active=(state?.ciRepairs??[]).find(repair=>repair.sending||repair.canResume||repair.canStop);return active&&!values.some(run=>run.checkout===active.summary.checkout&&ciIdentity(run)===ciIdentity(active.summary))?[active.summary,...values]:values;}
function openCI(summary:CICompactSummary){if(editLayout||cardDrag.session||cardDrag.saving)return;ciView.select(summary);if(expanded!=='ci')animateGrid(()=>{expanded='ci';catalogOpen=false;renderGrid();});scheduleWorkspace();}
const blockNodes=new Map<Block,{node:HTMLElement;title:HTMLElement;caption:HTMLButtonElement;summary:HTMLElement;content:HTMLElement;editor:HTMLElement}>();
const cleanupCard=new CleanupCard(t,role=>void runRole(role,{},true),id=>void perform(async()=>{
 await tool('cancel_local_task',{taskID:id});await refresh();
}));

function cleanupLaunch(role:CleanupTool){
 const action=uiAction(role),configuration=action?toolConfiguration(action):null;
 const effects=state?.interface?.toolEffects?.[role]??t(configuration?.effectsKey??'tools.effects.'+role);
 return {available:!!configuration&&!configuration.missing.length,help:[effects,t('cleanup.xcodeQuit'),...configuration?.missing??[]].join(' ')};
}

function renderCleanup(host:HTMLElement,visible:boolean){
 if(cleanupCard.host.parentElement!==host)host.replaceChildren(cleanupCard.host);
 const scope=stableJSON([state?.lifecycle?.instanceID,state?.context?.checkoutId]);
 const unavailable=busy||stale||!!state?.checkoutLocked||!state?.context;
 cleanupCard.update(scope,state?.cleanup,visible&&!panelIsHidden(),unavailable,{
  derivedDataCleanup:cleanupLaunch('derivedDataCleanup'),
  fullCleanup:cleanupLaunch('fullCleanup')
 });
}
const formNodes=new Map<string,{signature:string;node:HTMLElement;update:()=>void}>();
const previews=new Map<string,{taskID:string;fingerprint:string;plan?:{files:{path:string;exists:boolean}[];digest:string;canGenerate?:boolean}}>();
let buildValues:Record<string,string>={backend:'cli',scheme:'',configuration:'',destinationID:'',workspaceTab:'',testPlan:'',testIdentifiers:'',simulatorConfirmed:'false'};
let buildCatalogue:any=null;
const contextLabel=button('',()=>void loadBranches(),false,'branch-current'),workStatus=button('',()=>{const active=[...state!.tasks.map(t=>({...t,type:'task' as const})),...(state!.builds??[]).map(t=>({...t,type:'build' as const}))].find(t=>['running','preparing'].includes(t.status));if(active)selectItem(active.type,active.id);historyOpen=true;render();},false,'quiet');const contextSettings=button('⚙',()=>{settingsOpen=!settingsOpen;render();},false,'quiet');contextSettings.setAttribute('aria-label',t('settings'));
const branchSwitchPanel=new BranchSwitchPanel({tool,t,refresh,open:url=>transport.openLink(url),error:showError});
contextBar.append(contextLabel,branchSwitchPanel.preference,contextSettings,workStatus);contextBar.after(branchSwitchPanel.status);
const chrome=new PanelChrome({t,preference:branchSwitchPanel.preference,branches:()=>void loadBranches(),retryBranches:()=>void requestBranches(),switchBranch:branch=>void switchBranch(branch),cancelBranch:()=>branchSwitchPanel.cancelCurrent(),refresh:()=>void refresh(true),newAction:()=>{if(editLayout){togglePlacementCatalog();return;}catalogOpen=!catalogOpen;render();},history:()=>{historyOpen=!historyOpen;render();},edit:beginEdit,setup:operation=>void setup(operation),bind:()=>void perform(requestBinding),select:activity=>selectItem(activity.type,activity.id)});
shell.prepend(chrome.host);
function currentLayout(){return cardDrag.layout??editLayout??savedLayout;}
const refreshUsage=async(providers:AIUsageSnapshot['providers'][number]['id'][],manual:boolean)=>{
 await tool('panel_refresh_ai_usage',{providers,manual});
 await refresh(false,true);
};
const compactUsage=new AIUsageCard(t,refreshUsage,link),extendedUsage=new AIUsageCard(t,refreshUsage,link);
function blockTitle(block:Block){const kind=({generateUI:"ui",generateModule:"module",generateFeature:"feature"} as Record<string,string>)[block];if(kind&&state?.interface?.generatorTitles?.[kind])return state.interface.generatorTitles[kind];const family=toolForRole(block);if(family&&state?.interface?.toolTitles?.[family])return state.interface.toolTitles[family];return state?.serviceTools?.find(p=>p.block===block)?.title??state?.customPanels?.find(p=>p.block===block)?.title??t('block.'+block);}
const customPanelViews=new Map<string,ProfilePanel>();
const serviceViews=new Map<string,ServiceToolPanel>();
function renderServiceTool(block:Block,host:HTMLElement){
 const definition=state?.serviceTools?.find(p=>p.block===block);
 if(!definition||!state?.context)return;
 let view=serviceViews.get(block);
 if(!view){view=new ServiceToolPanel(definition,tool,t,()=>openBlock(block));serviceViews.set(block,view);}
 const target=state.customPanels?.find(panel=>panel.id===definition.environmentPanelID)?.block;
 const present=!!target&&savedLayout.rows.some(row=>row.slots.includes(target));
 view.update(host,stableJSON([state.context,state.tasks.filter(task=>task.panelResult).map(task=>[task.id,task.status,task.panelResult])]),
  target?{present,open:()=>void revealServiceEnvironment(target)}:null);
}

/** Add only on the explicit recovery action and use the layout's revision check. */
async function revealServiceEnvironment(target:Block){
 if(editLayout||cardDrag.session||cardDrag.saving)return;
 if(!savedLayout.rows.some(row=>row.slots.includes(target))){
  const origin=savedLayout;
  const next=change(origin,layout=>{add(layout,target,'mini');compact(layout,target);});
  try{
   savedLayout=validate(await tool('panel_save_layout',{layout:next,expectedRevision:origin.revision}));
   if(state)state.layout=savedLayout;
  }catch(error){showError(error);return;}
 }
 if(expanded!==target)openBlock(target);else renderGrid();
 const view=blockNodes.get(target);
 view?.node.scrollIntoView({block:'nearest'});
 view?.node.querySelector<HTMLElement>('.profile-panel input')?.focus({preventScroll:true});
}
function renderCustomPanel(block:Block,host:HTMLElement){const definition=state?.customPanels?.find(p=>p.block===block);if(!definition||!state?.context)return;let view=customPanelViews.get(block);if(!view){view=new ProfilePanel(definition,tool,t,()=>actionValues.get(definition.actionID)??{},draft=>{actionValues.set(definition.actionID,draft);scheduleWorkspace();});customPanelViews.set(block,view);}view.update(host,state.context);}
function scheduleWorkspace(immediate=false){
 if(preview||!workspaceLoaded)return;
 clearTimeout(saveTimer);
 const save=()=>{void tool('panel_save_workspace',{workspace:{expanded,simulatorView:{deviceID:watchedSimulatorID,compact:compactSimulatorWatching},toolSelection:selectedTool,toolGenerator,selection:selection?selection.type+':'+selection.id:null,drafts:{...Object.fromEntries(actionValues),builds:buildValues}}}).catch(showError);};
 if(immediate)save();else saveTimer=setTimeout(save,350);
}
let panelAppearance:CodexAppearance|undefined;
let compactSimulatorWatching=false;
let watchedSimulatorID:string|null=null;
const appearanceState=new AppearanceState();
const appearancePicker=new AppearancePicker(t,async(value,expectedRevision)=>{
 let reply;try{reply=await tool('panel_set_appearance',{appearance:value,expectedRevision});}catch(error){if(error instanceof ToolFailure&&error.code==='appearanceConflict')await refresh();throw error;}
 if(reply?.codexAppearance?.selection!==value||!Number.isSafeInteger(reply.codexAppearance.revision)||reply.codexAppearance.revision<expectedRevision)throw new Error(t('appearance.saveFailed'));
 appearanceState.accept(reply.codexAppearance,undefined);if(state)state.codexAppearance=appearanceState.snapshot;render();return appearanceState.snapshot!;
},async value=>{
 if(!isRetro(value))return true;
 const family=value==='windows95'?'Mimic Win95':'Mimic Tahoma';
 try{const regular=await document.fonts.load(`11px "${family}"`,'Проверка Ёё'),bold=await document.fonts.load(`bold 11px "${family}"`,'Проверка Ёё');const caption=value==='windowsXP'?await document.fonts.load('bold 13px "Mimic XP Caption"','Проверка Ёё'):regular;return regular.length>0&&bold.length>0&&caption.length>0;}catch{return false;}
});
installTooltips();
installRetroInteractions();
function installWorkspace(next:State){
 syncCILaunchContext();
 const appearance=appearanceState.accept(next.codexAppearance,next.appearance);
 appearancePicker.update(appearanceState.snapshot);
 if(appearance!==panelAppearance){cardDrag.cancel();cancelRetroInteractions();panelAppearance=appearance;document.documentElement.dataset.appearance=appearance;document.documentElement.dataset.retro=String(isRetro(appearance));}

 if(next.toolsPreferences&&next.toolsPreferences.revision>=toolsPreferences.revision)try{toolsPreferences=validateFavorites(next.toolsPreferences);}catch{/* Retain the last valid selection. */}
 if(!editLayout&&!cardDrag.session&&!cardDrag.saving&&next.layout&&next.layout.revision>=savedLayout.revision){try{savedLayout=validate(next.layout);}catch{/* Keep the last valid layout. */}}
 if(!workspaceLoaded&&next.context&&next.workspace!==undefined){workspaceLoaded=true;for(const form of formNodes.values())form.signature='';const workspace=next.workspace;expanded=workspace?.expanded??null;watchedSimulatorID=workspace?.simulatorView?.deviceID??null;compactSimulatorWatching=!!workspace?.simulatorView?.compact&&!!watchedSimulatorID;
  if((expanded==='simulators'||compactSimulatorWatching)&&(watchedSimulatorID||!workspace?.simulatorView))simulatorPanel.restoreViewer(watchedSimulatorID);
  selectedTool=workspace?.toolSelection??null;toolGenerator=workspace?.toolGenerator??'ui';for(const [id,values]of Object.entries(workspace?.drafts??{})){if(id==='builds')buildValues={...buildValues,...values,simulatorConfirmed:'false'};else if(next.actions.some(a=>a.id===id))actionValues.set(id,Object.fromEntries(Object.entries(values).filter(([field])=>next.actions.find(a=>a.id===id)!.parameters.some(p=>p.id===field))));}if(workspace?.selection){const [type,...parts]=workspace.selection.split(':');if(type==='task'||type==='run'||type==='build'){selection={type,id:parts.join(':')};historyOpen=true;}}}
}
function edit(operation:(layout:Layout)=>void,pinned?:Block){if(!editLayout)return;try{animateGrid(()=>{editLayout=change(editLayout!,l=>{operation(l);compact(l,pinned);});renderGrid();});}catch(e){showError(e instanceof Error?new Error(t(e.message)):e);}}
function openBlock(block:Block,fromCard=false){
 if(block==='cleanup'||block==='macros'||editLayout||cardDrag.session||cardDrag.saving)return;
 if(block==='builds'&&buildPanel.openFailure())return;
 if(block==='utils')selectedTool=null;
 if(block==='generateUI')toolGenerator='ui';if(block==='generateModule')toolGenerator='module';if(block==='generateFeature')toolGenerator='feature';
 if(block==='ci'&&expanded!=='ci'&&ciSummaries()[0])ciView.select(ciSummaries()[0]);
 if(block==='simulators')compactSimulatorWatching=false;
 animateGrid(()=>{expanded=expanded===block?null:block;catalogOpen=false;renderGrid();});
 const content=blockNodes.get(block)?.content;
 if(content&&!content.hidden&&expanded===block)animateDisclosure(content);
 if(fromCard&&block==='simulators'&&expanded===block)void simulatorPanel.openViewer();
 scheduleWorkspace();
}
function beginEdit(focusToolbar=false){
 if(cardDrag.session||cardDrag.saving)return;
 for(const view of blockNodes.values())view.editor.dataset.layout='';
 layoutOrigin=structuredClone(savedLayout);editLayout=structuredClone(savedLayout);expanded=null;catalogOpen=false;layoutConflict=false;render();
 if(focusToolbar)toolbar.querySelector('button')?.focus({preventScroll:true});
}
async function finishEdit(){
 if(!editLayout)return;
 const draft=editLayout,origin=layoutOrigin;
 await perform(async()=>{
  try{
   const layout=validate(await tool('panel_save_layout',{layout:draft,expectedRevision:origin!.revision}));
   if(editLayout!==draft||layoutOrigin!==origin)return;
   savedLayout=layout;if(state)state.layout=layout;
   closePlacementCatalog(false);editLayout=null;layoutOrigin=null;layoutConflict=false;scheduleWorkspace();
  }catch(error){
   if(editLayout===draft&&error instanceof ToolFailure&&error.code==='layoutConflict'){layoutConflict=true;return;}
   throw error;
  }
 });
}
function cancelEdit(){if(busy)return;cardDrag.cancel();closePlacementCatalog(false);editLayout=null;layoutOrigin=null;layoutConflict=false;render();}
async function loadSavedLayout(){
 await perform(async()=>{
  const next=await tool('get_state') as State;
  if(!next.layout)throw new Error(t('layout.invalid'));
  savedLayout=validate(next.layout);
  accept(next);beginEdit();
 });
 if(editLayout&&!layoutConflict)toolbar.querySelector<HTMLButtonElement>('.placement-trigger')?.focus({preventScroll:true});
}
function editMenu(block:Block){const host=element('details','','placement-menu'),summary=element('summary',t('layout.options'));host.append(summary);const list=element('div','','placement-actions');
 const size=currentLayout().rows.find(r=>r.slots.includes(block))!.slots.length;
 if(block!=='cleanup')list.append(button(t(size===1?'layout.mini':'layout.full'),()=>edit(l=>resize(l,block,size===1?'mini':'full'),block)));
 const rows=currentLayout().rows,index=rows.findIndex(r=>r.slots.includes(block));
 list.append(button(t('layout.up'),()=>edit(l=>move(l,block,l.rows[index-1]?.id),block),index===0),button(t('layout.down'),()=>edit(l=>move(l,block,l.rows[index+2]?.id),block),index===rows.length-1));
 const replacement=element('select');replacement.setAttribute('aria-label',t('layout.replace'));replacement.append(new Option(t('layout.replace'),''));for(const kind of availableBlocks().filter(b=>!currentLayout().rows.some(r=>r.slots.includes(b))))replacement.append(new Option(blockTitle(kind),kind));replacement.onchange=()=>{if(replacement.value)edit(l=>replace(l,block,replacement.value as Block));};list.append(replacement);
 if(size===2){const join=element('select');join.setAttribute('aria-label',t('layout.join'));join.append(new Option(t('layout.join'),''));for(const row of rows.filter(r=>r.slots.length===2&&r.slots.some(x=>x===null)&&!r.slots.includes(block))){join.append(new Option(row.slots.map(b=>b?blockTitle(b):t('layout.empty')).join(' · '),row.id));}join.onchange=()=>edit(l=>move(l,block,join.value,rows.find(r=>r.id===join.value)!.slots.indexOf(null)),block);list.append(join);}
 list.append(button(t('layout.remove'),()=>edit(l=>remove(l,block))));host.append(list);return host;
}
function blockStatus(block:Block){
 const pending=(item:{status:string})=>['queued','preparing','running','triggering','pending'].includes(item.status);
 if(block==='builds'){const item=state?.buildCardActivityID!==undefined?state.builds?.find(r=>r.id===state?.buildCardActivityID):state?.builds?.find(pending);return item?t(item.needsInput?'notification.input':item.status):t('ready');}
 if(block==='simulators')return simulatorPanel.summary();
 const roles=block==='utils'?['generateUI','generateModule','generateFeature','localization','protocols','format','fullCleanup','derivedDataCleanup']:block==='ci'?['uiTests','qualityGates','beta']:[block];
 const ids=new Set(state?.interface?.bindings.filter(binding=>roles.includes(binding.role)).map(binding=>binding.actionID));const items=[...(state?.tasks??[]),...(state?.runs??[])].filter(item=>item.actionID&&ids.has(item.actionID)).sort((a,b)=>b.createdAt.localeCompare(a.createdAt));const item=items.find(pending)??items[0];return item?t('needsInput'in item&&item.needsInput?'notification.input':item.status):t('ready');
}
function blockAccent(block:Block){return block==='bootstrap'?'#4F7CAC':block==='builds'?'#7166A5':['ci','uiTests','qualityGates','beta'].includes(block)?'#768D60':block==='simulators'?'#4F8D9E':'#438B82';}
function blockIcon(block:Block){const path=block==='bootstrap'?'<path d="m3 6 9-4 9 4v12l-9 4-9-4Z M3 6l9 4 9-4 M12 10v12 M7 4l10 4"/>':block==='builds'?'<path d="m14 3 7 7-3 3-3-3L5 21l-3-3L13 7l-2-2Z"/>':block==='simulators'?'<rect x="6" y="2" width="12" height="20" rx="2"/><path d="M10 5h4 M11 19h2"/>':['ci','uiTests','qualityGates','beta'].includes(block)?'<path d="m12 2 3 3 4 1 1 4 2 2-2 3-1 4-4 1-3 2-3-2-4-1-1-4-2-3 2-2 1-4 4-1Z M7 12l3 3 6-6"/>':'<path d="M14 3a6 6 0 0 0-7 7L2 17l5 5 7-7a6 6 0 0 0 7-7l-4 4-4-4 4-4Z"/>';return '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">'+path+'</svg>';}
function renderGrid(){
 syncCILaunchContext();
 const visualExpanded=expanded==='cleanup'||expanded==='macros'||cardDrag.session?.gesture.phase==='dragging'||expanded==='simulators'&&state?.simulator?.visible!==true?null:expanded;
 const pilot=state?.macroPilot;
 const layout=currentLayout(),rows=structuredClone(layout.rows).map(row=>({...row,slots:row.slots.map(block=>block==='simulators'&&state?.simulator?.visible!==true||block==='macros'&&!pilot?null:block)})).filter(row=>row.slots.some(Boolean));gridHost.dataset.layoutRevision=String(layout.revision);if(visualExpanded&&!rows.some(r=>r.slots.includes(visualExpanded)))rows.unshift({id:'transient',slots:[visualExpanded]});
 const narrow=isCompact(),hasTargets=!!editLayout||cardDrag.session?.gesture.phase==='dragging';
 gridHost.classList.toggle('single-column',narrow);
 // Ordinary cards still span the entire narrow grid. Cleanup keeps its saved half.
 gridHost.style.gridTemplateColumns=narrow&&rows.some(row=>row.slots.includes('cleanup'))?'repeat(2,minmax(0,1fr))':'';
 const visualSlots=(row:Layout['rows'][number])=>!narrow||!hasTargets&&row.slots.includes('cleanup')&&row.slots.includes(null)?1:row.slots.length;
 const visualRow=(index:number,slot=0)=>narrow?rows.slice(0,index).reduce((total,row)=>total+visualSlots(row),0)+(rows[index]&&visualSlots(rows[index])!==1?slot:0)+1:index+1;
 gridHost.style.gridTemplateRows=rows.flatMap(row=>Array(visualSlots(row)).fill('auto')).join(' ')+(hasTargets?' 32px':'');
 for(const block of [...new Set([...catalog,...(state?.customPanels??[]).map(p=>p.block),...(state?.serviceTools??[]).map(p=>p.block),...blockNodes.keys()])]){let view=blockNodes.get(block);if(!view){const node=element('section','','card panel-block');node.dataset.block=block;const activate=()=>openBlock(block,true);const title=block==='cleanup'?element('div','','block-title'):button('',activate,false,'block-title');const icon=element('span','','block-icon');icon.setAttribute('aria-hidden','true');icon.innerHTML=blockIcon(block);title.append(icon,element('span',blockTitle(block),'block-name'));node.onpointerdown=event=>cardDrag.start(event,block);const summary=element('div','','block-summary');const content=element('div','','block-content'),editor=element('div','','block-editor');const caption=button('',activate,false,'retro-caption');caption.dataset.caption='maximize';node.append(title,caption,summary,editor,content);view={node,title,caption,summary,content,editor};node.onclick=event=>{if(!editLayout&&!cardDrag.session&&!cardDrag.saving&&!isBlockControl(event.target as HTMLElement))activate();};blockNodes.set(block,view);gridHost.append(node);}
  const rowIndex=rows.findIndex(r=>r.slots.includes(block)),row=rows[rowIndex];const peer=!!row&&!!visualExpanded&&row.slots.includes(visualExpanded)&&visualExpanded!==block;
  if(block==='simulators')simulatorPanel.setVisible(rowIndex>=0&&!peer&&(visualExpanded===block||compactSimulatorWatching)&&!editLayout);view.node.hidden=rowIndex<0||peer;view.node.inert=peer||rowIndex<0;view.node.setAttribute('aria-hidden',String(peer||rowIndex<0));if(!row){if(block==='cleanup')cleanupCard.hide();if(block==='macros')pilotMacroPanel.place();continue;}
  const isExpanded=visualExpanded===block&&!editLayout;const showFullBootstrap=block==='bootstrap'&&row.slots.length===1&&!editLayout;view.node.style.gridRow=isExpanded&&narrow&&row.slots.length===2?`${visualRow(rowIndex)} / span 2`:String(visualRow(rowIndex,row.slots.indexOf(block)));view.node.style.gridColumn=(narrow&&block!=='cleanup')||isExpanded||row.slots.length===1?'1 / -1':String(row.slots.indexOf(block)+1);view.node.classList.toggle('full-bootstrap',showFullBootstrap);view.node.style.setProperty('--block-accent',blockAccent(block));view.node.classList.toggle('expanded',isExpanded);view.node.classList.toggle('mini',row.slots.length===2&&!isExpanded);
  if(block==='simulators'){view.node.classList.toggle('compact-simulator-view',compactSimulatorWatching&&!isExpanded);simulatorPanel.setCardHeader(isExpanded&&view.title instanceof HTMLButtonElement?view.title:null,()=>openBlock(block));}
  view.title.querySelector('.block-name')!.textContent=isRetro(panelAppearance)&&['bootstrap','builds'].includes(block)?t('appearance.title.'+block):blockTitle(block);
  view.caption.dataset.caption=isExpanded?'restore':'maximize';view.caption.setAttribute('aria-label',t(isExpanded?'appearance.restore':'appearance.expand')+' '+blockTitle(block));view.caption.disabled=!!editLayout;if(view.title instanceof HTMLButtonElement){view.title.setAttribute('aria-expanded',String(isExpanded));view.title.disabled=!!editLayout;}const showCompactSimulator=block==='simulators'&&compactSimulatorWatching&&!editLayout;
  view.content.hidden=block==='bootstrap'?!!editLayout:!isExpanded&&!showFullBootstrap&&!showCompactSimulator;view.content.inert=view.content.hidden;view.summary.hidden=block==='bootstrap'||isExpanded||showFullBootstrap||!!editLayout;view.editor.hidden=!editLayout;
  if(block.startsWith('profile:')){view.content.hidden=true;view.content.inert=true;view.summary.hidden=!!editLayout;if(state?.serviceTools?.some(p=>p.block===block))renderServiceTool(block,view.summary);else renderCustomPanel(block,view.summary);
  }else if(block==='builds'){if(!isExpanded)buildPanel.update(view.summary,row.slots.length===1&&!narrow?'full':'mini',state?.context??null,(state?.builds??[]) as BuildRecord[],!!editLayout,state?.buildCardActivityID);
  }else if(block==='macros'){
   view.title.hidden=!editLayout;view.caption.hidden=true;view.content.hidden=true;view.content.inert=true;
   view.node.classList.toggle('macro-launcher-card',!editLayout);
   view.summary.classList.add('macro-launcher-host');
   view.summary.hidden=!!editLayout;
   if(pilot&&!editLayout&&!peer){
    if(pilotMacroPanel.host.parentElement!==view.summary)view.summary.replaceChildren(pilotMacroPanel.host);
    pilotMacroPanel.place({wide:row.slots.length===1,scope:stableJSON([pilot.profileID,pilot.checkout,pilot.branch]),checkout:pilot.checkout,branch:pilot.branch});
    pilotMacroPanel.update(pilot.snapshot);
   }else pilotMacroPanel.place();
  }else if(block==='cleanup'){
   view.title.hidden=!editLayout&&!isRetro(panelAppearance);view.caption.hidden=true;
   renderCleanup(view.summary,!peer&&!editLayout);
  }else if(block==='workItem'){
   view.title.hidden=!editLayout&&!isRetro(panelAppearance);view.summary.hidden=!!editLayout;view.content.hidden=true;view.content.inert=true;workPanel.update(view.summary,row.slots.length===1&&!narrow,state?.work,state?.context??null);
  }else if(isCIAction(block)){
   view.node.classList.add('ci-action-card');
   if(!editLayout&&!peer){
    if(isExpanded)renderCIActionCard(block,view.content,true);
    else if(expanded!=='ci'||ciLaunchKind!==block)renderCIActionCard(block,view.summary,row.slots.length===1);
   }
  }else if(block==='ci'){
   const summaries=ciSummaries();
   view.summary.classList.toggle('ci-loading',!summaries.length&&state?.ciLoading===true);
   ciView.update(summaries,state?.context?.checkoutId,isExpanded,state?.ciLoading,state?.ciScopeID??undefined,state?.ciAccount??summaries[0]?.accountUsername??undefined,state?.ciConfigured!==false);
   ciView.setQueue(ciLaunchRun?(state?.runs.find(run=>run.id===ciLaunchRun!.id)??ciLaunchRun):state?.runs.find(run=>run.status==='queued'&&!!run.actionID&&['uiTests','qualityGates','beta'].some(kind=>uiAction(kind)?.id===run.actionID)));
   ciView.updateRepair(state?.ciRepairs??[]);
   if(state?.ciConfigured===false)renderCISetup(view.summary,row.slots.length===1&&!narrow,t,()=>void setup('credentials'));
   else if(!summaries.length&&state?.ciLoading){if(!view.summary.querySelector('.ci-skeleton')){view.summary.replaceChildren();const placeholder=element('div','','ci-skeleton');placeholder.setAttribute('aria-label',t('ci.loading'));placeholder.append(element('span'),element('span'),element('span'));view.summary.append(placeholder);}}
   else{renderCompactRuns(view.summary,summaries.slice(0,row.slots.length===1&&!narrow?2:1),t,openCI,link,analyzeCI);renderRepairCompact(view.summary,state?.ciRepairs??[],t,controlCIRepair);}
   let account=view.title.querySelector<HTMLElement>('.ci-account');if(!account){account=element('span','','ci-account');view.title.append(account);}
   const username=summaries[0]?.accountUsername??state?.ciAccount;account.textContent=username?'@'+username:'';setTooltip(account, account.textContent);account.hidden=!username;
  }else if(block==='ai'){
   view.title.querySelector('.block-name')!.textContent=isExpanded?t('usage.title'):blockTitle(block);
   const card=isExpanded?extendedUsage:compactUsage;
   card.update(isExpanded?view.content:view.summary,state?.aiUsage??undefined,isExpanded?'extended':row.slots.length===1?'full':'mini');
  }else if(block==='utils'){view.title.hidden=!isExpanded&&!editLayout;renderToolsCompact(view.summary,row.slots.length===1&&!narrow);
  }else if(block==='simulators'){ensureBlockContent(block,view.content);if(!editLayout)simulatorPanel.prepareSelection();renderSimulatorCompact(view.summary);
  }else{view.summary.textContent=blockStatus(block);setTooltip(view.summary, view.summary.textContent);}
  if(editLayout&&view.editor.dataset.layout!==stableJSON(layout)){view.editor.dataset.layout=stableJSON(layout);const grip=button(t('layout.drag'),()=>{},false,'drag-handle');grip.setAttribute('aria-label',t('layout.drag')+' '+blockTitle(block));grip.onkeydown=event=>{if(event.key==='ArrowUp'||event.key==='ArrowDown'){event.preventDefault();const index=editLayout!.rows.findIndex(r=>r.slots.includes(block));if(event.key==='ArrowUp'&&index>0)edit(l=>move(l,block,l.rows[index-1].id));if(event.key==='ArrowDown')edit(l=>move(l,block,l.rows[index+2]?.id),block);}};view.editor.replaceChildren(grip,editMenu(block));}
  if(block==='bootstrap'){ensureBootstrapContent(view.content);updateBootstrap(isExpanded? 'expanded':row.slots.length===1?'full':'mini',!!editLayout||view.node.hidden);}else if(block!=='ai'&&!isCIAction(block)&&(isExpanded||showFullBootstrap||showCompactSimulator))ensureBlockContent(block,view.content);
 }
 const placeholders=hasTargets?stableJSON(layout)+narrow+!!editLayout:'';if(gridHost.dataset.placeholders!==placeholders){gridHost.dataset.placeholders=placeholders;gridHost.querySelectorAll('.empty-slot,.grid-end').forEach(n=>n.remove());
 if(hasTargets){for(const [index,row]of rows.entries())if(row.slots.length===2)for(const slot of [0,1])if(row.slots[slot]===null){const empty=element('div','','empty-slot');empty.dataset.row=row.id;empty.dataset.slot=String(slot);empty.style.gridRow=String(visualRow(index,slot));empty.style.gridColumn=narrow?'1 / -1':String(slot+1);empty.classList.toggle('drag-slot',!editLayout);const choose=element('select');choose.setAttribute('aria-label',t('layout.add'));choose.append(new Option(t('layout.add'),''));for(const kind of availableBlocks().filter(b=>!layout.rows.some(r=>r.slots.includes(b))))choose.append(new Option(blockTitle(kind),kind));choose.onchange=()=>edit(l=>{add(l,choose.value as Block,'mini');move(l,choose.value as Block,row.id,slot);});if(editLayout)empty.append(choose);gridHost.append(empty);}
  const end=element('div',t('layout.end'),'grid-end');end.style.gridColumn='1 / -1';end.style.gridRow=String(visualRow(rows.length));gridHost.append(end);
 }
 }
 for(const form of formNodes.values())form.update();
}
let keyboardMotion=false;
window.addEventListener('keydown',()=>{keyboardMotion=true;gridHost.classList.add('keyboard-motion');for(const view of blockNodes.values())view.node.style.transform='';},true);window.addEventListener('pointerdown',()=>{keyboardMotion=false;gridHost.classList.remove('keyboard-motion');},true);
/** Only the changed label fades. Polling does not animate a retained control or clock. */
function animateStatus(label:HTMLElement){
 const motion=designTokens.motion;
 label.getAnimations().forEach(animation=>animation.cancel());
 if(isRetro(panelAppearance)||keyboardMotion)return;
 label.animate([{opacity:0},{opacity:1}],{duration:matchMedia('(prefers-reduced-motion: reduce)').matches?motion.reducedMS:motion.statusMS,
  easing:`cubic-bezier(${motion.easeOut.join(',')})`});
}

/** The grid commits layout once; the reveal clips only the newly visible content. */
function animateDisclosure(content:HTMLElement){
 content.getAnimations().forEach(animation=>animation.cancel());
 if(keyboardMotion||isRetro(panelAppearance))return;
 const motion=designTokens.motion,reduced=matchMedia('(prefers-reduced-motion: reduce)').matches;
 const frames=reduced?[{opacity:0},{opacity:1}]
  :[{opacity:0,clipPath:'inset(0 0 100% 0)'},{opacity:1,clipPath:'inset(0)'}];
 content.animate(frames,{duration:reduced?motion.reducedMS:motion.disclosureMS,easing:`cubic-bezier(${motion.easeOut.join(',')})`});
}
/** Current visual positions retarget an unfinished transition; keyboard and Reduce Motion change instantly. */
function animateGrid(mutation:()=>void){
 const before=new Map(Array.from(blockNodes,([kind,v])=>[kind,v.node.hidden?null:v.node.getBoundingClientRect()]));mutation();
 if(isRetro(panelAppearance)||keyboardMotion||matchMedia('(prefers-reduced-motion: reduce)').matches)return;
 for(const [kind,v]of blockNodes){const old=before.get(kind);if(!old||v.node.hidden||v.node.classList.contains('dragging'))continue;const next=v.node.getBoundingClientRect(),dx=Math.abs(old.width-next.width)>next.width*.1?0:old.x-next.x,dy=old.y-next.y;if(Math.abs(dx)+Math.abs(dy)<1)continue;
  v.node.style.transition='none';v.node.style.transform=`translate(${dx}px,${dy}px)`;v.node.getBoundingClientRect();v.node.style.transition='';v.node.style.transform='';
 }
}
// MARK: - Direct card rearrangement
const compactMedia=matchMedia('(max-width:479px)');
let largeText=false;
function isCompact(){return compactMedia.matches||largeText;}
const textProbe=element('span');textProbe.setAttribute('aria-hidden','true');textProbe.style.cssText='position:absolute;pointer-events:none;visibility:hidden;height:1rem;width:1rem;inset:0';document.body.append(textProbe);
new ResizeObserver(()=>{const textHeight=textProbe.getBoundingClientRect().height;document.documentElement.style.setProperty('--bootstrap-text-scale',String(Math.max(1,textHeight/13)));const next=textHeight>18;if(next!==largeText){largeText=next;document.documentElement.dataset.largeText=String(next);cardDrag.cancel();renderGrid();}}).observe(textProbe);
const cardDrag=new CardDragController({
 grid:gridHost,toolbar,nodes:blockNodes,getLayout:currentLayout,editing:()=>!!editLayout,blocked:()=>busy,
 render:renderGrid,animate:animateGrid,
 commit:async(next,origin,editing)=>{
  if(editing){editLayout=next;return;}
  savedLayout=next;
  try{const result=validate(await tool('panel_save_layout',{layout:next,expectedRevision:origin.revision}));savedLayout=result;if(state)state.layout=result;}
  catch(failure){savedLayout=origin;if(failure instanceof ToolFailure&&failure.code==='layoutConflict'){try{const latest=await tool('get_state') as State;if(latest.layout)savedLayout=validate(latest.layout);accept(latest);}catch{/* Keep the valid pre-drag value when offline. */}showError(new Error(t('layout.drag.conflict')));}else showError(new Error(t('layout.drag.failed')));if(state)state.layout=savedLayout;}
  finally{render();}
 }
});
compactMedia.addEventListener('change',()=>{cardDrag.cancel();renderGrid();});
window.addEventListener('keydown',event=>{if(event.key==='Escape'&&!event.isComposing){if(placementCatalog.matches(':popover-open')){event.preventDefault();closePlacementCatalog();}else if(cardDrag.session){cardDrag.cancel();event.preventDefault();event.stopImmediatePropagation();}else if(editLayout)cancelEdit();else if(expanded){expanded=null;renderGrid();scheduleWorkspace();}}});
// MARK: - Bootstrap card
let bootstrapView:{host:HTMLElement;controls:HTMLElement;buttons:HTMLButtonElement[];launchers:HTMLElement;platform:HTMLElement;notice:HTMLElement;stages:HTMLElement;result:HTMLElement;footer:HTMLElement;technical:HTMLDetailsElement;state:HTMLElement;time:HTMLElement;progress:HTMLProgressElement;actions:HTMLElement;error:HTMLElement;region:HTMLElement;overlay:HTMLButtonElement;diagnostic:HTMLElement}|null=null;
let bootstrapTerminal:PrivateTerminal|null=null;
const bootstrapPlaceholderLabels={title:t('bootstrap.terminal.title'),example:t('bootstrap.terminal.example'),queued:t('bootstrap.terminal.queued'),waiting:t('bootstrap.terminal.waiting'),unavailable:t('bootstrap.terminal.unavailable')};
let bootstrapIdlePlaceholder:BootstrapTerminalPlaceholder|null=null;
let bootstrapTerminalTask:string|null=null;
let bootstrapMode='full',bootstrapHidden=false,bootstrapLaunching=false,bootstrapLaunchError='',bootstrapLaunchPlatform:'ios'|'tvos'='ios';
let bootstrapFailedAttempt:LocalTask|null=null;
let diagnosticNode:HTMLElement|null=null,diagnosticNodeSnapshot:Diagnostic|null=null;
function diagnosticEditor(){
 if(diagnosticNode&&diagnosticNodeSnapshot===diagnostic){updateDiagnosticEditor();return diagnosticNode;}
 const box=element('section','','bootstrap-diagnostic'),area=element('textarea','','diagnostic-text'),note=element('textarea');
 const fields=element('div','','diagnostic-fields'),feedback=element('p','','diagnostic-message');
 feedback.setAttribute('role','status');feedback.tabIndex=-1;
 area.value=fragment;area.setAttribute('aria-label',t('diagnostic'));area.oninput=()=>fragment=area.value;
 note.value=comment;note.rows=1;note.setAttribute('aria-label',t('comment'));note.oninput=()=>comment=note.value;
 const submit=button(t(openCode?'diagnostic.sendCurrent':'send'),()=>void send(),busy||!preview&&!canSend(),'primary');submit.dataset.action='diagnostic-send';
 const sendActions=element('div','','diagnostic-actions');
 sendActions.append(submit);
 if(openCode){
  const newChat=button(t('diagnostic.sendNew'),()=>void send(true),busy,'quiet');
  newChat.dataset.action='diagnostic-send';sendActions.append(newChat);
 }
 const utility=element('div','','diagnostic-actions diagnostic-utility');
 const copy=button(t('task.output.copy'),async()=>{
  try{await navigator.clipboard.writeText(area.value);feedback.textContent=t('diagnostic.copied');feedback.hidden=false;}
  catch{feedback.textContent=t('diagnostic.copyFailed');feedback.hidden=false;}
 },false,'quiet');
 const close=button(t('diagnostic.close'),()=>{
  const parent=box.closest('.history-row,.panel-block'),trigger=parent?.querySelector<HTMLElement>('button[data-action=analyze], .bootstrap-diagnostic-analyze, .item, .block-title');
  diagnostic=null;diagnosticNode=null;render();trigger?.focus({preventScroll:true});
 },false,'quiet');
 utility.append(copy,close);
 fields.append(element('h3',t('diagnostic.title')),element('p',t('review')));
 if(diagnostic?.outputUnavailable)fields.append(element('p',t('diagnostic.noOutput'),'diagnostic-incomplete'));
 if(diagnostic?.truncated)fields.append(element('p',t('diagnostic.truncated'),'diagnostic-incomplete'));
 fields.append(area,element('span',t('comment'),'diagnostic-note-label'),note,sendActions,utility);
 box.append(fields,feedback);
 diagnosticNode=box;diagnosticNodeSnapshot=diagnostic;updateDiagnosticEditor();return box;
}

function updateDiagnosticEditor(){
 if(!diagnostic){diagnosticNode?.remove();diagnosticNode=null;diagnosticNodeSnapshot=null;return;}
 if(!diagnosticNode||diagnosticNodeSnapshot!==diagnostic)return;
 const delivery=diagnosticDelivery.get(diagnostic),pending=delivery?.stage==='pending',sent=delivery?.stage==='sent';
 const fields=diagnosticNode.querySelector<HTMLElement>('.diagnostic-fields')!;
 const feedback=diagnosticNode.querySelector<HTMLElement>('.diagnostic-message')!;
 const moveFocus=sent&&!fields.hidden&&fields.contains(document.activeElement);
 fields.hidden=sent;
 fields.querySelectorAll<HTMLTextAreaElement>('textarea').forEach(input=>input.readOnly=pending);
 fields.querySelectorAll<HTMLButtonElement>('[data-action=diagnostic-send]').forEach(button=>{
  button.disabled=busy||diagnosticSending!==null||sent||delivery?.stage==='unknown'||(!preview&&!canSend());
  button.hidden=delivery?.stage==='unknown';
 });
 if(delivery||(!preview&&!canSend())){
  const message=delivery?.message??t('unsupported');
  if(feedback.textContent!==message){feedback.textContent=message;animateStatus(feedback);}
  feedback.dataset.stage=delivery?.stage??'error';feedback.hidden=false;
 }
 if(moveFocus)feedback.focus({preventScroll:true});
}
function ensureBootstrapContent(host:HTMLElement){
 if(bootstrapView){if(bootstrapView.host!==host){host.append(...Array.from(bootstrapView.host.children));bootstrapView.host=host;}return;}
 host.classList.add('bootstrap-content');const projectCaption=element('p','','retro-bootstrap-project');const controls=element('div','','bootstrap-controls'),launchers=element('div','','bootstrap-launchers');
 const buttons=(['ios','tvos'] as const).map(platform=>button(platform==='ios'?'iOS':'tvOS',()=>void launchBootstrap(platform),false,'primary'));
 for(const [i,b]of buttons.entries()){b.dataset.platform=i===0?'ios':'tvos';setTooltip(b, t(i===0?'bootstrap_ios':'bootstrap_tvos'));const icon=element('span','','bootstrap-platform-icon');icon.setAttribute('aria-hidden','true');icon.innerHTML=i===0?'<svg viewBox="0 0 16 16"><rect x="4.5" y="1.5" width="7" height="13" rx="1.5"/><path d="M7 3h2M7.5 12.5h1"/></svg>':'<svg viewBox="0 0 16 16"><rect x="1.5" y="2.5" width="13" height="9" rx="1.5"/><path d="M5 14h6M8 11.5V14"/></svg>';b.prepend(icon);launchers.append(b);}
 const platform=element('span','','bootstrap-platform'),notice=element('p','','bootstrap-notice'),stages=element('div','','bootstrap-stages');
 const stateLabel=element('p','','bootstrap-state'),time=element('span','','bootstrap-time'),progress=element('progress','','bootstrap-progress');progress.max=1;
 const actions=element('div','','bootstrap-actions'),failure=element('p','','error bootstrap-error');
 const noticeIcon=element('span','','bootstrap-notice-icon');noticeIcon.setAttribute('aria-hidden','true');noticeIcon.innerHTML='<svg viewBox="0 0 16 16"><circle cx="8" cy="8" r="6"/><path d="M8 4.5v4M8 11h.01"/></svg>';notice.append(noticeIcon,element('span',t('bootstrap.xcode.launch.notice')));
 const result=element('div','','bootstrap-result'),footer=element('div','','bootstrap-details-footer'),technical=element('details','','bootstrap-technical');technical.append(element('summary',t('task.technical')),element('p','','mono'));
 result.append(stateLabel,time,progress);controls.append(projectCaption,launchers,platform,actions,result,notice,stages,failure);
 const region=element('div','','bootstrap-terminal-region'),overlay=button(t('bootstrap.error.agent'),()=>{const task=currentBootstrap();if(task){if(expanded!=='bootstrap')openBlock('bootstrap');void analyze(task.id,true);}},false,'bootstrap-agent-overlay');
 const idle=element('div','','bootstrap-terminal-idle');new TerminalSelection(idle);bootstrapIdlePlaceholder=new BootstrapTerminalPlaceholder(bootstrapPlaceholderLabels,true);idle.append(bootstrapIdlePlaceholder.host);region.append(idle,overlay);
 const diagnosticHost=element('div','','bootstrap-diagnostic-host');footer.append(technical);host.append(controls,region,footer,diagnosticHost);
 bootstrapView={host,controls,buttons,launchers,platform,notice,stages,result,footer,technical,state:stateLabel,time,progress,actions,error:failure,region,overlay,diagnostic:diagnosticHost};
}
async function launchBootstrap(platform:'ios'|'tvos'){
 const context=state?.context,action=uiAction('bootstrap');if(busy||stale||!context||!action||currentBootstrap()?.canCancel)return;
 bootstrapLaunchPlatform=platform;bootstrapLaunching=true;bootstrapLaunchError='';bootstrapFailedAttempt=null;let attempt:LocalTask|null=null;
 try{await runRole('bootstrap',{platform,device:'true',match:'true',full:'true',dependencies:'true',uiDependencies:'false',setup:'true'},true,id=>{attempt={id,actionID:action.id,title:t(platform==='ios'?'bootstrap_ios':'bootstrap_tvos'),status:'failed',createdAt:new Date().toISOString(),context:structuredClone(context),diagnosticAvailable:true,canCancel:false,bootstrap:{platform,phase:'failed',fraction:0}};});}
 finally{const error=feedback.message();bootstrapLaunching=false;bootstrapLaunchError=cleanFragment(error,8192);if(attempt&&error)bootstrapFailedAttempt={...(attempt as LocalTask),error:bootstrapLaunchError};updateBootstrap();}
}
function currentBootstrap(){if(!state?.context)return undefined;if(bootstrapFailedAttempt?.context.checkoutId===state.context.checkoutId)return bootstrapFailedAttempt;return state?.tasks.find(task=>task.bootstrap&&['queued','running'].includes(task.status))??state?.tasks.find(task=>task.bootstrap);}
function bootstrapDarkTheme(){const theme=document.documentElement.dataset.theme;return theme==='dark'||theme!=='light'&&matchMedia('(prefers-color-scheme: dark)').matches;}
function updateBootstrap(mode=bootstrapMode,hidden=bootstrapHidden){
 bootstrapMode=mode;bootstrapHidden=hidden;const view=bootstrapView;if(!view)return;
 const caption=view.controls.querySelector<HTMLElement>('.retro-bootstrap-project')!;caption.textContent=(state?.context?.checkoutId.split('/').filter(Boolean).at(-1)??t('noCheckout'))+' · '+t('appearance.preparation');
 const task=currentBootstrap(),live=!!task&&['queued','running'].includes(task.status),active=live||bootstrapLaunching;
 for(const b of view.buttons)b.disabled=busy||stale||!state?.context||!uiAction('bootstrap')||active;
 view.launchers.hidden=active;view.platform.hidden=!active;view.platform.textContent=(bootstrapLaunching?bootstrapLaunchPlatform:task?.bootstrap?.platform)==='tvos'?'tvOS':'iOS';
 view.notice.hidden=active;view.stages.hidden=mode!=='expanded'||!live||task?.status!=='running';
 if(mode==='expanded'&&view.notice.parentElement!==view.host)view.host.insertBefore(view.notice,view.footer);
 else if(mode!=='expanded'&&view.notice.parentElement!==view.controls)view.controls.insertBefore(view.notice,view.stages);
 view.footer.hidden=mode!=='expanded';view.technical.hidden=!task;
 view.technical.querySelector('p')!.textContent=task?[task.context.checkoutId,task.context.branch,task.context.sha,task.context.xcode].join('\n'):'';
 caption.hidden=!!task;
 const actionsHost=mode==='expanded'?view.footer:view.controls;
 if(view.launchers.parentElement!==actionsHost){if(mode==='expanded')actionsHost.prepend(view.launchers);else actionsHost.prepend(view.launchers);}
 if(view.actions.parentElement!==actionsHost){if(mode==='expanded')actionsHost.prepend(view.actions);else actionsHost.insertBefore(view.actions,view.result);}
 const overlayHost=mode==='expanded'?view.footer:view.region;
 if(view.overlay.parentElement!==overlayHost){if(mode==='expanded')overlayHost.insertBefore(view.overlay,view.technical);else overlayHost.append(view.overlay);}
 view.region.hidden=mode==='mini';view.region.inert=mode==='mini'||hidden;
 const phaseKey='bootstrap.phase.'+task?.bootstrap?.phase;
 view.state.textContent=bootstrapLaunching?t('bootstrap.phase.checking'):task?(task.status==='running'&&task.progress?task.progress:phaseKey in ru?t(phaseKey):t(task.status)):'';
 view.state.className='bootstrap-state status '+(task?.status??'idle');view.state.classList.toggle('bootstrap-live-state',active);
 view.state.hidden=!view.state.textContent;setTooltip(view.state, view.state.textContent);
 const seconds=task?.startedAt?Math.max(0,Math.floor(((task.finishedAt?Date.parse(task.finishedAt):Date.now())-Date.parse(task.startedAt))/1000)):0;
 const duration=String(Math.floor(seconds/60)).padStart(2,'0')+':'+String(seconds%60).padStart(2,'0');
 view.time.textContent=task?(active?'':(task.bootstrap!.platform==='tvos'?'tvOS':'iOS'))+(task.startedAt?(active?'':' · ')+duration:''):'';view.time.hidden=!view.time.textContent||task?.bootstrap?.phase==='blocked';
 view.progress.value=task?.bootstrap?.fraction??0;view.progress.hidden=!active||task?.bootstrap?.phase==='blocked';
 view.error.textContent=bootstrapLaunchError||task?.error||'';view.error.hidden=mode!=='expanded'||!view.error.textContent;
 const stages=task?.bootstrap?.stages??['dependencies','uiTests','setup'],completed=task?.bootstrap?.completedStages??[];
 view.stages.replaceChildren(...stages.map(stage=>{const done=completed.includes(stage),current=live&&task?.status==='running'&&task.bootstrap?.currentStage===stage,node=element('span',(done?'✓ ':current?'◉ ':'○ ')+t('stage.short.'+stage));node.dataset.state=done?'complete':current?'running':'pending';return node;}));
 const actionSignature=stableJSON([task?.id,task?.status,task?.bootstrap?.phase,busy,mode,bootstrapLaunching]);
 if(view.actions.dataset.signature!==actionSignature){view.actions.dataset.signature=actionSignature;view.actions.replaceChildren();
  if(task?.bootstrap?.phase==='blocked')view.actions.append(button(t('bootstrap.retry'),()=>void perform(async()=>{await tool('panel_bootstrap_control',{taskID:task.id,operation:'retry'});await refresh();}),busy));
  if(active)view.actions.append(button(t(task?.status==='running'?'stop':'bootstrap.cancel'),()=>void perform(async()=>{if(task){await tool('cancel_local_task',{taskID:task.id});await refresh();}}),busy||!task?.canCancel));
  if(task?.bootstrap?.phase==='blocked'&&mode==='expanded')view.actions.append(button(t('bootstrap.activateXcode'),()=>void perform(async()=>{await tool('panel_bootstrap_control',{taskID:task.id,operation:'activateXcode'});await refresh();}),busy));
 }
 view.actions.hidden=!active;
 view.overlay.hidden=!task||!['failed','interrupted'].includes(task.status);view.overlay.disabled=busy;
 view.region.classList.toggle('has-error',!view.overlay.hidden&&mode!=='expanded');
 const failedAdmission=!!task&&task.id===bootstrapFailedAttempt?.id;
 if(task&&!failedAdmission){
  if(!bootstrapTerminal){bootstrapTerminal=new PrivateTerminal(tool,showError,{waiting:t('bootstrap.terminal.waiting'),unavailable:t('noOutput')});view.region.prepend(bootstrapTerminal.host);}
  bootstrapTerminal.host.hidden=false;view.region.querySelector<HTMLElement>('.bootstrap-terminal-idle')!.hidden=true;
  bootstrapTerminal.setTaskStatus(task.status);bootstrapTerminal.setBootstrapPlaceholder(bootstrapPlaceholderLabels,task.bootstrap!.platform,true);
  if(bootstrapTerminalTask!==task.id){bootstrapTerminalTask=task.id;void bootstrapTerminal.attach(task.id).catch(showError);}
  bootstrapTerminal.setBootstrapPresentation(mode==='expanded'?12:10,bootstrapDarkTheme(),matchMedia('(prefers-contrast: more)').matches,panelAppearance);
  bootstrapTerminal.setVisibility(mode!=='mini'&&!hidden);bootstrapTerminal.setTaskStatus(task.status);
 }else {
  if(bootstrapTerminalTask){bootstrapTerminalTask=null;void bootstrapTerminal?.detach();}
  if(bootstrapTerminal)bootstrapTerminal.host.hidden=true;
  view.region.querySelector<HTMLElement>('.bootstrap-terminal-idle')!.hidden=false;
  bootstrapIdlePlaceholder?.update(failedAdmission?'unavailable':'idle',task?.bootstrap?.platform??bootstrapLaunchPlatform);
 }
 if(diagnostic&&diagnosticSource==='bootstrap'&&diagnostic.task.id===task?.id){const editor=diagnosticEditor();if(editor.parentElement!==view.diagnostic)view.diagnostic.replaceChildren(editor);view.diagnostic.hidden=mode!=='expanded';}
 else{view.diagnostic.replaceChildren();view.diagnostic.hidden=true;}
 updateDiagnosticEditor();
}
/** Persist the selected mode and CI identity before handing the request to this chat. */
async function analyzeCI(summary:CICompactSummary,mode:'analyze'|'repairAndPush'='repairAndPush',selectedJobIDs?:number[]){
 if(!preview&&!canSend())throw new Error(t('ci.analysis.unavailable'));
 if(preview){fixtureCIAnalysisCount++;if(fixtureCIAnalysisDelay)await new Promise(resolve=>setTimeout(resolve,fixtureCIAnalysisDelay));if(fixtureCIAnalysisFailure)throw new Error(t('ci.analysis.unavailable'));fixtureSentMessage=JSON.stringify({mode,identity:ciIdentity(summary),selectedJobIDs:selectedJobIDs??summary.failedChecks?.map(job=>job.id)});return 'ci.analysis.sent';}
 const result=await tool('panel_prepare_ci_request',{identity:ciIdentity(summary),checkout:summary.checkout,mode,requestID:crypto.randomUUID(),...(selectedJobIDs?{selectedJobIDs}:{})});
 const sent=await ciRepairDelivery.tick(result.sessionID);
 await refresh(false,true);
 if(sent===false)throw new Error(t('ci.analysis.unavailable'));
 return sent?'ci.analysis.sent':'ci.repair.stage.created';
}
async function controlCIRepair(sessionID:string,operation:'resume'|'stop'){
 if(operation==='resume'&&(panelIsHidden()||!canSend()))throw new Error(t('ci.analysis.unavailable'));
 await tool('panel_ci_control',{sessionID,operation});
 if(operation==='resume'){
  const sent=await ciRepairDelivery.tick(sessionID);
  await refresh(false,true);
  if(sent===false)throw new Error(t('ci.analysis.unavailable'));
 }else await refresh(false,true);
}
const tickCI=()=>{
 if(!preview)void ciRepairDelivery.tick();
 const view=blockNodes.get('ci');if(!view||!ciSummaries().some(ciActive))return;
 if(!view.summary.hidden){const row=currentLayout().rows.find(row=>row.slots.includes('ci'));renderCompactRuns(view.summary,ciSummaries().slice(0,row?.slots.length===1&&!isCompact()?2:1),t,openCI,link,analyzeCI);renderRepairCompact(view.summary,state?.ciRepairs??[],t,controlCIRepair);}
 ciView.tick();
};
const tickBootstrap=()=>{buildPanel.tick();if(currentBootstrap()?.status==='running')updateBootstrap();if(historyOpen)updateHistoryClocks();const view=blockNodes.get('utils');if(view&&!view.summary.hidden&&toolRecords().some(task=>['queued','running'].includes(task.status)))renderToolsCompact(view.summary,currentLayout().rows.find(r=>r.slots.includes('utils'))?.slots.length===1&&!isCompact());for(const [id,form]of formNodes){const action=state?.actions.find(a=>a.id===id);if(action&&toolForAction(action)&&form.node.isConnected&&toolBusy(toolForAction(action)!))form.update();}};

// MARK: - Shared project tools
/** Profile labels are data; every absent label resolves to a neutral bundled string. */
function toolTitle(id:ToolID){return state?.interface?.toolTitles?.[id]??t('tool.name.'+id);}
function toolDescription(id:ToolID){return state?.interface?.toolDescriptions?.[id]??t('tools.description.'+id);}
function generatorDescription(kind:string){return state?.interface?.generatorDescriptions?.[kind]??t('generator.'+kind+'.description');}
function generatorTitle(kind:string){return state?.interface?.generatorTitles?.[kind]??t('tools.generator.'+kind);}
function toolForAction(action:Action){const role=state?.interface?.bindings.find(binding=>binding.actionID===action.id)?.role;return role?toolForRole(role):undefined;}
function toolRecords(){return [...new Map([...(state?.queue??[]),...(state?.tasks??[])].map(task=>[task.id,task])).values()];}
function currentToolTask(id:ToolID){return toolTask(toolRecords(),id,state?.context?.checkoutId);}
/** Preview tasks remain distinct from file creation, while exposing their own cancellation. */
function compactToolTask(id:ToolID){
 const execution=currentToolTask(id);if(execution&&['queued','running'].includes(execution.status))return execution;
 return toolRecords().filter(task=>task.context?.checkoutId===state?.context?.checkoutId&&task.toolID===id&&task.isPreview&&['queued','running'].includes(task.status)).sort((a,b)=>a.createdAt.localeCompare(b.createdAt))[0]??execution;
}
function toolBusy(id:ToolID){return toolRecords().some(task=>task.context?.checkoutId===state?.context?.checkoutId&&task.toolID===id&&['queued','running'].includes(task.status));}
function openProjectTool(id:ToolID){if(editLayout||cardDrag.session||cardDrag.saving)return;selectedTool=id;expanded='utils';catalogOpen=false;renderGrid();scheduleWorkspace();}
function taskDescription(task:LocalTask){return[t(task.status),elapsed(task)].filter(Boolean).join(' · ');}
async function saveToolFavorites(favorites:ToolID[]){await perform(async()=>{try{toolsPreferences=validateFavorites(await tool('panel_save_tools_preferences',{favorites,expectedRevision:toolsPreferences.revision}));if(!favorites.length)notice=t('tools.favorites.restored');await refresh();}catch(error){await refresh();if(error instanceof ToolFailure&&error.code==='toolsConflict')throw new Error(t('tools.favorites.conflict'));throw error;}});}
function toggleTool(id:ToolID){const current=toolsPreferences.favorites;void saveToolFavorites(current.includes(id)?current.filter(value=>value!==id):[...current,id]);}
function moveTool(id:ToolID,offset:number){const favorites=[...toolsPreferences.favorites],index=favorites.indexOf(id);if(index<0||index+offset<0||index+offset>=favorites.length)return;[favorites[index],favorites[index+offset]]=[favorites[index+offset],favorites[index]];void saveToolFavorites(favorites);}
const compactToolRows=new Map<ToolID,{row:HTMLButtonElement;wrapper:HTMLElement;run:HTMLButtonElement}>();
const toolsPopup=element('section','','tools-popover'),toolsPopupHeader=element('div','','tools-popover-header'),toolsPopupBody=element('div');
toolsPopup.popover='auto';toolsPopup.setAttribute('role','dialog');toolsPopup.setAttribute('aria-label',t('tools.compact.catalog'));
toolsPopupHeader.append(element('strong',t('tools.compact.catalog')),button(t('tools.compact.close'),()=>toolsPopup.hidePopover(),false,'quiet'));
toolsPopup.append(toolsPopupHeader,toolsPopupBody);shell.append(toolsPopup);
let toolsPopupTool:ToolID|null=null,toolsPopupAnchor:HTMLElement|null=null,toolsPopupContext='';
toolsPopup.addEventListener('toggle',()=>{if(!toolsPopup.matches(':popover-open')){toolsPopupAnchor?.setAttribute('aria-expanded','false');if(toolsPopupAnchor?.isConnected)toolsPopupAnchor.focus({preventScroll:true});}});
/** A retained, anchored surface reuses forms and their task/preview owner without expanding the card. */
function openCompactTool(id:ToolID|null,anchor:HTMLElement){
 if(editLayout||cardDrag.session||cardDrag.saving)return;
 toolsPopupTool=id;toolsPopupAnchor=anchor;toolsPopupContext=stableJSON(state?.context);
 toolsPopupBody.dataset.toolsPage='';updateToolsPopup();
 if(!toolsPopup.matches(':popover-open'))toolsPopup.showPopover();
 anchor.setAttribute('aria-expanded','true');
 const rect=anchor.getBoundingClientRect(),width=Math.min(420,innerWidth-24);toolsPopup.style.width=width+'px';
 toolsPopup.style.left=Math.max(12,Math.min(rect.left,innerWidth-width-12))+'px';
 toolsPopup.style.top=Math.max(12,Math.min(rect.bottom+8,innerHeight-toolsPopup.offsetHeight-12))+'px';
 toolsPopup.querySelector<HTMLElement>('input:not([hidden]),select:not([hidden]),button')?.focus({preventScroll:true});
}
function updateToolsPopup(){
 toolsPopupHeader.querySelector('strong')!.textContent=toolsPopupTool?toolTitle(toolsPopupTool):t('tools.compact.catalog');
 if(toolsPopupTool)ensureToolForm(toolsPopupTool,toolsPopupBody,false);
 else ensureToolsCatalog(toolsPopupBody,(id,anchor)=>openCompactTool(id,anchor));
}
function renderToolsCompact(host:HTMLElement,full:boolean){
 host.classList.add('tools-compact');host.classList.toggle('tools-wide',full);
 if(!host.querySelector('.tools-compact-header')){
  const header=element('div','','tools-compact-header'),catalog=button('···',()=>openCompactTool(null,catalog),false,'quiet tools-catalog-trigger');catalog.setAttribute('aria-label',t('tools.compact.catalog'));catalog.setAttribute('aria-haspopup','dialog');
  header.append(element('strong',blockTitle('utils')),catalog);
  host.replaceChildren(header,element('div','','tools-list'),element('div','','tools-empty'));
 }
 host.querySelector('.tools-compact-header strong')!.textContent=blockTitle('utils');
 const list=host.querySelector<HTMLElement>('.tools-list')!,empty=host.querySelector<HTMLElement>('.tools-empty')!;
 const available=tools.some(id=>!!uiAction(id==='generation'?generatorRole():toolRoles[id][0]));
 const noContext=!state?.context,noTools=!noContext&&!available;
 list.hidden=noContext||noTools;empty.hidden=!noContext&&!noTools;
 const emptyKey=noContext?'tools.compact.noContext':'tools.unavailable';
 if(empty.dataset.message!==emptyKey){
  empty.dataset.message=emptyKey;
  const setupAction=button(t(noContext?'binding.request':'tools.settings'),
   ()=>{if(noContext)void perform(requestBinding);else chrome.openSettings(setupAction);},false,'quiet');
  empty.replaceChildren(element('p',t(emptyKey)),setupAction);
 }
 const ids=new Set(toolsPreferences.favorites);for(const child of Array.from(list.children))if(!ids.has((child as HTMLElement).dataset.tool as ToolID))child.remove();
 for(const [index,id]of toolsPreferences.favorites.entries()){
  let cached=compactToolRows.get(id);
  if(!cached){
   const wrapper=element('div','','tools-compact-row');wrapper.dataset.tool=id;
   wrapper.onpointerdown=event=>event.stopPropagation();wrapper.onclick=event=>event.stopPropagation();
   const row=button('',()=>openCompactTool(id,row),false,'tools-favorite');row.dataset.tool=id;
   row.setAttribute('aria-haspopup','dialog');
   row.append(element('span',['generation','localization','format'].includes(id)?'':toolSymbols[id],'tools-icon'),element('span',toolTitle(id),'tools-name'));
   const run=button('',()=>void runCompactTool(id,run),false,'tools-compact-action retro-tool-run');run.dataset.compactRun=id;
   wrapper.append(row,element('span','','tools-annotation'),run);cached={row,wrapper,run};compactToolRows.set(id,cached);
  }
  const {row,wrapper,run}=cached,task=compactToolTask(id),description=toolDescription(id),active=toolBusy(id),failed=!!task&&['failed','interrupted'].includes(task.status);
  row.querySelector('.tools-name')!.textContent=toolTitle(id);
  const annotation=wrapper.querySelector<HTMLElement>('.tools-annotation')!;
  annotation.textContent=task?taskDescription(task):description;annotation.classList.toggle('tools-task-annotation',!!task);
  setTooltip(row, [toolTitle(id),description,task?taskDescription(task):''].filter(Boolean).join('\n'));row.setAttribute('aria-label',(row.dataset.mimicTooltip ?? ''));
  const role=id==='generation'?generatorRole():toolRoles[id][0],action=uiAction(role),configuration=action?toolConfiguration(action):null;
  const label=t(active?'stop':failed?'tools.compact.retry':id==='generation'?'tools.compact.preview':id==='localization'?'tools.compact.update':id.endsWith('Cleanup')?'tools.compact.review':'run');
  const signature=label+'|'+(task?.status??'');
  if(run.dataset.label!==signature){run.dataset.label=signature;run.replaceChildren();const badge=element('span',task?statusSymbols[task.status]??'':'','tools-state');badge.dataset.status=task?.status??'';badge.setAttribute('aria-hidden','true');const symbol=element('span',active?'■':id==='generation'||id.endsWith('Cleanup')?'→':'▶','tools-action-symbol');symbol.setAttribute('aria-hidden','true');run.append(badge,element('span',label,'tools-action-label'),symbol);}
  run.classList.toggle('tools-primary',id==='generation'&&!active);wrapper.dataset.active=String(active);
  run.disabled=busy||stale||!!editLayout||!!state?.checkoutLocked||!state?.context||(active?!task?.canCancel:!action);
  run.setAttribute('aria-label',label+' · '+toolTitle(id)+(task?' · '+taskDescription(task):''));setTooltip(run, configuration?.missing.join(', ')??'');
  if(list.children[index]!==wrapper)list.insertBefore(wrapper,list.children[index]??null);
 }
 if(toolsPopup.matches(':popover-open')){
  if(toolsPopupContext!==stableJSON(state?.context)||editLayout)toolsPopup.hidePopover();else updateToolsPopup();
 }
}
/** All launches still pass through the same readiness, preview digest and native admission. */
async function runCompactTool(id:ToolID,anchor:HTMLElement){
 const task=compactToolTask(id);
 if(toolBusy(id)){if(task?.canCancel)await perform(async()=>{await tool('cancel_local_task',{taskID:task.id});await refresh();});return;}
 const action=uiAction(id==='generation'?generatorRole():toolRoles[id][0]);if(!action||!state?.context||busy||stale)return;
 const configuration=toolConfiguration(action);
 const values={...Object.fromEntries(action.parameters.map(p=>[p.id,p.defaultValue])),...actionValues.get(action.id)};
 if(id==='generation'||id.endsWith('Cleanup')||!configuration||configuration.missing.length||action.parameters.some(p=>p.required&&!values[p.id])||task&&['failed','interrupted'].includes(task.status)){
  openCompactTool(id,anchor);return;
 }
 actionValues.set(action.id,values);await runAction(action,true);
}

/** Observe and disconnect the retained viewer directly; compact watching never requires Extended. */
function renderSimulatorCompact(host:HTMLElement){
 if(!host.querySelector('.retro-sim-actions')){
  const device=element('select','','sim-compact-device');
  device.setAttribute('aria-label',t('sim.v2.choose'));
  device.onchange=()=>void simulatorPanel.selectCompactDevice(device.value);
  const status=element('span','','sim-compact-status');
  status.setAttribute('role','status');
  host.replaceChildren(device,status);
  const actions=element('div','','retro-sim-actions');
  const connect=button(t('sim.connection.connectButton'),()=>{
   const controls=simulatorPanel.compactState();
   if(controls.action==='chooseDevice'){device.focus();return;}
   if(controls.action==='devices'){void simulatorPanel.performConnectionAction();return;}
   compactSimulatorWatching=true;renderGrid();
   void simulatorPanel.performConnectionAction().finally(()=>{
    if(!simulatorPanel.compactState().connected){
     const restoreFocus=host.closest('.panel-block')?.contains(document.activeElement)||document.activeElement===document.body;
     compactSimulatorWatching=false;renderGrid();
     if(restoreFocus&&!connect.hidden&&!connect.disabled)connect.focus({preventScroll:true});
    }else renderGrid();
   });
  },false,'primary retro-sim-watch');
  const workspace=button(t('sim.v2.chooseWorkspace'),()=>{simulatorPanel.setVisible(true);void simulatorPanel.chooseWorkspace().finally(()=>renderGrid());},false,'sim-compact-choose');
  const stop=button(t('sim.v2.disconnect'),()=>{compactSimulatorWatching=false;void simulatorPanel.disconnectViewer().finally(()=>renderGrid());},false,'retro-sim-stop');
  const cancel=button(t('sim.connection.cancelWorkspace'),()=>void simulatorPanel.cancelWorkspaceSelection().finally(()=>renderGrid()),false,'sim-compact-cancel');
  actions.append(connect,workspace,cancel,stop);host.append(actions);
  const help=element('details','','sim-compact-helper');
  help.append(element('summary',t('sim.connection.reconnectHelp')),element('p',simulatorPanel.reconnectInstructions));
  host.append(help);
 }
 const controls=simulatorPanel.compactState();
 const incompatible=controls.helper==='incompatible';
 const device=host.querySelector<HTMLSelectElement>('.sim-compact-device')!,signature=JSON.stringify(controls.devices);
 if(device.dataset.options!==signature){device.replaceChildren(new Option(t('sim.v2.choose'),''),...controls.devices.map(d=>new Option(d.label,d.id)));device.dataset.options=signature;}
 if(device.value!==(controls.selectedDeviceID??''))device.value=controls.selectedDeviceID??'';
 device.hidden=!controls.devices.length||controls.workspaceAction||incompatible&&!controls.connected;
 device.disabled=controls.blocked;
 const status=host.querySelector<HTMLElement>('.sim-compact-status')!;
 const label=incompatible?t('sim.helper.incompatible'):controls.status;
 if(status.textContent!==label)status.textContent=label;
 status.classList.toggle('warning',incompatible);
 status.classList.toggle('error',!incompatible&&controls.phase==='error');
 const help=host.querySelector<HTMLDetailsElement>('.sim-compact-helper')!;
 help.hidden=!incompatible&&controls.helper!=='outdated';
 if(help.hidden)help.open=false;
 const connect=host.querySelector<HTMLButtonElement>('.retro-sim-watch')!,workspace=host.querySelector<HTMLButtonElement>('.sim-compact-choose')!;
 const stop=host.querySelector<HTMLButtonElement>('.retro-sim-stop')!,cancel=host.querySelector<HTMLButtonElement>('.sim-compact-cancel')!;
 connect.hidden=controls.connected||controls.workspaceAction||incompatible||!controls.devices.length&&controls.action==='connect';
 connect.textContent=t(controls.action==='devices'?'sim.v2.refreshDevices':controls.action==='chooseDevice'?'sim.v2.choose':'sim.connection.connectButton');
 connect.disabled=!!editLayout||controls.blocked||controls.action==='connect'&&!device.value;
 workspace.hidden=controls.connected||!controls.workspaceAction||incompatible;
 workspace.textContent=t(controls.choosingWorkspace?'sim.connection.showWorkspace':'sim.v2.chooseWorkspace');
 workspace.classList.toggle('primary',!controls.choosingWorkspace);
 workspace.disabled=!!editLayout||controls.blocked;
 stop.hidden=!controls.connected;
 stop.disabled=!!editLayout||controls.blocked;
 cancel.hidden=!controls.choosingWorkspace;
}

function ensureToolsContent(host:HTMLElement){
 if(selectedTool){ensureToolForm(selectedTool,host,true);return;}
 ensureToolsCatalog(host);
}
function ensureToolsCatalog(host:HTMLElement,select:(id:ToolID,anchor:HTMLElement)=>void=(id)=>openProjectTool(id)){
 if(host.dataset.toolsPage!=='catalog'){host.replaceChildren();host.dataset.toolsPage='catalog';for(const id of tools){if(id==='fullCleanup')host.append(element('hr'));const row=element('div','','tools-catalog-row');row.dataset.tool=id;
  const open=button('',()=>select(id,open),false,'tools-catalog-open');open.append(element('span',toolSymbols[id],'tools-icon'));const caption=element('span','','tools-catalog-caption');caption.append(element('strong',toolTitle(id)),element('span',toolDescription(id),'muted'));open.append(caption);row.append(open);
  const up=button('↑',()=>moveTool(id,-1),false,'quiet tools-move'),down=button('↓',()=>moveTool(id,1),false,'quiet tools-move'),pin=button('☆',()=>toggleTool(id),false,'quiet tools-pin');up.dataset.direction='up';down.dataset.direction='down';setTooltip(up, t('tools.move.up'));setTooltip(down, t('tools.move.down'));pin.dataset.pin=id;row.append(up,down,pin);host.append(row);
 }}
 for(const id of tools){const row=host.querySelector<HTMLElement>('[data-tool="'+id+'"]')!,index=toolsPreferences.favorites.indexOf(id);row.querySelector('strong')!.textContent=toolTitle(id);const up=row.querySelector<HTMLButtonElement>('[data-direction="up"]')!,down=row.querySelector<HTMLButtonElement>('[data-direction="down"]')!,pin=row.querySelector<HTMLButtonElement>('[data-pin]')!;
  up.hidden=down.hidden=index<0;up.disabled=busy||index<=0;down.disabled=busy||index<0||index>=toolsPreferences.favorites.length-1;pin.disabled=busy||index<0&&toolsPreferences.favorites.length===3;pin.textContent=index<0?'☆':'★';setTooltip(pin, t(index<0?'tools.pin':'tools.unpin'));pin.setAttribute('aria-label',(pin.dataset.mimicTooltip ?? '')+' · '+toolTitle(id));pin.setAttribute('aria-pressed',String(index>=0));
 }
}
function generatorRole(){return toolGenerator==='ui'?'generateUI':toolGenerator==='module'?'generateModule':'generateFeature';}
function ensureToolForm(id:ToolID,host:HTMLElement,back:boolean){
 const role=(id==='generation'?generatorRole():toolRoles[id][0]) as Block;
 const signature=stableJSON([id,role,back,state?.context?.checkoutId,state?.context?.profileRevision,state?.interface]);
 if(host.dataset.toolsPage!==signature){host.dataset.toolsPage=signature;host.replaceChildren();if(back){const previous=button('‹ '+t('tools.back'),()=>{selectedTool=null;renderGrid();scheduleWorkspace();},false,'quiet tools-back');host.append(previous);}
  host.append(element('h3',toolTitle(id)));
  if(id==='generation'){const tabs=element('div','','tools-tabs');tabs.setAttribute('role','tablist');tabs.setAttribute('aria-label',t('generator.type'));for(const [kind,label]of [['ui','tools.generator.ui'],['module','tools.generator.module'],['feature','tools.generator.feature']] as const){const tab=button(generatorTitle(kind),()=>{toolGenerator=kind;ensureToolForm(id,host,back);scheduleWorkspace();},false,'quiet');tab.setAttribute('role','tab');tab.setAttribute('aria-selected',String(kind===toolGenerator));tabs.append(tab);}host.append(tabs);}
  host.append(element('div','','tools-form-host'));
 }
 const formHost=host.querySelector<HTMLElement>('.tools-form-host')!,action=uiAction(role);
 if(action)ensureActionForm(action,role,formHost);
 else if(!formHost.querySelector('.tools-unavailable')){
  const setupAction=button(t('tools.settings'),()=>chrome.openSettings(setupAction),false,'quiet');
  formHost.replaceChildren(element('p',t('tools.unavailable'),'tools-unavailable error'),setupAction);
 }
}
const toolConfigurations=new Map<string,{missing:string[];command:string|null;effectsKey?:string}|null>();
let toolConfigurationRevision=0;
/** Only the private owner can supply commands; never execute them from the web view. */
function toolConfiguration(action:Action){
 if(!state?.context)return{missing:[t('needsBinding')],command:null};
 const parameters={...(actionValues.get(action.id)??{})},context=state.context,key=stableJSON([action.id,parameters,context]);
 if(!toolConfigurations.has(key)){
  if(toolConfigurations.size>50)toolConfigurations.delete(toolConfigurations.keys().next().value!);
  const revision=toolConfigurationRevision;toolConfigurations.set(key,null);
  void tool('panel_get_tool_configuration',{actionID:action.id,parameters,context}).then(value=>{if(revision!==toolConfigurationRevision)return;toolConfigurations.set(key,value);if(stableJSON(state?.context)===stableJSON(context))render();}).catch(error=>{if(revision!==toolConfigurationRevision)return;toolConfigurations.set(key,{missing:[error instanceof Error?error.message:t('error')],command:null});if(stableJSON(state?.context)===stableJSON(context))render();});
 }
 return toolConfigurations.get(key);
}
function renderToolTask(host:HTMLElement,id:ToolID){
 const task=currentToolTask(id);if(!task){host.replaceChildren();host.dataset.task='';return;}
 const signature=task.id+task.status+busy;if(host.dataset.task!==signature){host.dataset.task=signature;host.replaceChildren(element('p','','tools-task-status'));
  if(['queued','running'].includes(task.status)){if(task.status==='queued')host.append(element('p',t('tools.queue.explanation'),'muted'));const cancel=button(t('cancel'),()=>void perform(async()=>{await tool('cancel_local_task',{taskID:task.id});await refresh();}),busy||!task.canCancel,'quiet');cancel.dataset.action='tool-cancel';host.append(cancel);}
  const open=button(t('tools.task.open'),()=>selectItem('task',task.id),false,'quiet');open.dataset.action='tool-task-open';host.append(open);
 }
 host.querySelector('.tools-task-status')!.textContent=taskDescription(task);
}

function syncCILaunchContext(){
  const checkout=stableJSON([state?.context?.checkoutId,state?.context?.profileRevision,state?.ciScopeID??ciSummaries()[0]?.scopeID]);
  if(ciDraftCheckout!==checkout){
   ciDraftCheckout=checkout;ciLaunchKind=null;ciLaunchRun=null;
   dismissedCIActionRuns.clear();
   for(const kind of ciActionKinds){
    const action=uiAction(kind);if(action){actionValues.delete(action.id);formNodes.get(action.id)?.node.remove();formNodes.delete(action.id);remoteFields.delete(action.id);}
   }
   ciView.setQueue(null);
  }
}

/** Mini and Full keep the same form, branch validation and request ID as the expanded launcher. */
function renderCIActionCard(block:Block,host:HTMLElement,full:boolean){
 const action=uiAction(block),fromPoll=state?.runs.find(run=>run.actionID===action?.id);
 const run=ciLaunchRun?.actionID===action?.id&&ciLaunchRun
  ?(state?.runs.find(run=>run.id===ciLaunchRun?.id)??ciLaunchRun):fromPoll;
 host.dataset.ciFull=String(full);
 if(run&&run.id!==dismissedCIActionRuns.get(block)){
  const unknown=run.status==='unknown';
  const active=['queued','running','pending','created','preparing','submitting','triggering'].includes(run.status);
  const jobs=run.jobs??[],done=jobs.filter(job=>['success','failed','canceled','skipped'].includes(job.status)).length;
  const failed=jobs.filter(job=>job.status==='failed'&&!job.allowFailure).length;
  const label=unknown?t('ci.card.unknown'):active&&jobs.length
   ?t('ci.card.progress').replace('%d',String(done)).replace('%d',String(jobs.length))
   :failed?t('ci.card.failedChecks').replace('%d',String(failed)).replace('%d',String(jobs.length))
   :t('ci.status.'+run.status);
  let body=host.querySelector<HTMLElement>('.ci-action-run');
  if(body?.dataset.run!==run.id){
   body=element('div','','ci-action-run');body.dataset.run=run.id;
   const status=element('p','','ci-action-status'),branch=element('p','','ci-action-branch'),track=element('div','','ci-action-track'),fill=element('span');
   track.append(fill);track.setAttribute('role','progressbar');track.setAttribute('aria-label',t('ci.checks.progress'));
   body.append(status,branch,track,element('p',date(run.createdAt),'ci-action-time'),element('div','','ci-action-footer links'));
   host.replaceChildren(body);
  }
  const status=body.querySelector<HTMLElement>('.ci-action-status')!;
  if(status.textContent!==label){status.textContent=label;animateStatus(status);}
  status.dataset.tone=unknown?'warning':failed||run.status==='failed'?'error':run.status==='success'?'success':'active';
  const branch=body.querySelector<HTMLElement>('.ci-action-branch')!;
  branch.textContent=[run.branch,state?.context?.checkoutId.split('/').at(-1)].filter(Boolean).join(' · ');setTooltip(branch,run.branch);
  const track=body.querySelector<HTMLElement>('.ci-action-track')!;track.hidden=!active||['queued','submitting'].includes(run.status);
  if(jobs.length){track.setAttribute('aria-valuenow',String(Math.round(done/jobs.length*100)));}else track.removeAttribute('aria-valuenow');
  track.style.setProperty('--ci-action-fraction',String(jobs.length?done/jobs.length:0));
  const footer=body.querySelector<HTMLElement>('.ci-action-footer')!,signature=stableJSON([run.status,run.jenkinsURL,run.gitlabURL,run.jenkinsQueueURL]);
  if(footer.dataset.links!==signature){
   footer.dataset.links=signature;
   const jenkins=link(unknown?t('ci.card.checkQueue'):'Jenkins',run.jenkinsURL??(unknown?run.jenkinsQueueURL:undefined));
   const gitlab=link('GitLab',run.gitlabURL);
   footer.replaceChildren(...[jenkins,gitlab].filter(a=>a!==null));
   if(!active&&!unknown)footer.append(button(t('ci.card.new'),()=>{dismissedCIActionRuns.set(block,run.id);renderGrid();host.querySelector<HTMLElement>('.ci-branch-trigger')?.focus();},false,'quiet'));
  }
  return;
 }
 if(!action||state?.jenkinsConfigured!==true||state?.ciConfigured===false||jenkinsCredentialBlocked()){
  if(!host.querySelector('.ci-action-unavailable')){
   const box=element('div','','ci-action-unavailable');
   box.append(element('p',t('ci.launch.configure'),'muted'),button(t('settings'),()=>void setup('credentials'),false,'quiet'));
   host.replaceChildren(box);
  }
  return;
 }
 ensureActionForm(action,block,host,true);
}

function ensureBlockContent(block:Block,host:HTMLElement){if(block==='utils'){ensureToolsContent(host);return;}if(block==='bootstrap'){ensureBootstrapContent(host);return;}if(block==='simulators'){if(simulatorHost.parentElement!==host)host.append(simulatorHost);return;}if(block==='builds'){buildPanel.update(host,'extended',state?.context??null,(state?.builds??[]) as BuildRecord[],false,state?.buildCardActivityID);return;}
 if(block==='ci'){
  renderCIConnections(ciView.connections,state?.ciConnections??{gitlab:{configured:state?.ciConfigured!==false},jenkins:{configured:state?.jenkinsConfigured===true}},t,async operation=>{await tool('panel_setup',{operation});await refresh();});
  if(ciView.host.parentElement!==host)host.append(ciView.host);
  if(!ciView.launchHost.querySelector('.ci-launch-sections')){
   const sections=element('div','','ci-launch-sections');
   for(const kind of ['uiTests','qualityGates','beta'] as Block[]){
    const section=element('div','','ci-launch-section'),form=element('div','','ci-launch-form');
    const toggle=button(t('ci.launch.'+kind),()=>{
     ciLaunchKind=kind;ensureBlockContent('ci',host);
     form.querySelector<HTMLElement>('.ci-branch-trigger')?.focus({preventScroll:true});
    },false,'tool-choice ci-secondary-action');
    toggle.dataset.kind=kind;section.append(toggle,form);sections.append(section);
   }
   const credential=element('div','','ci-launch-credential');
   const note=element('p',t('ci.launch.credential'),'muted');
   const recover=button(t('ci.launch.recoverJenkins'),revealJenkinsConnection,false,'ci-secondary-action');
   credential.append(note,recover);
   sections.append(credential,element('p',t('ci.launch.configure'),'ci-launch-configuration muted'));
   ciView.launchHost.append(sections);
  }
  for(const section of Array.from(ciView.launchHost.querySelectorAll<HTMLElement>('.ci-launch-section'))){
   const toggle=section.querySelector<HTMLButtonElement>('.tool-choice')!,kind=toggle.dataset.kind as Block,action=uiAction(kind);
   const form=section.querySelector<HTMLElement>('.ci-launch-form')!;
   section.hidden=!action||ciLaunchKind!==null&&ciLaunchKind!==kind;toggle.hidden=ciLaunchKind===kind;
   toggle.disabled=busy||stale||!state?.jenkinsConfigured||jenkinsCredentialBlocked();
   toggle.setAttribute('aria-expanded',String(ciLaunchKind===kind));form.hidden=ciLaunchKind!==kind;
   if(action&&ciLaunchKind===kind)ensureActionForm(action,kind,form);
  }
  ciView.launchHost.querySelector<HTMLElement>('.ci-launch-credential')!.hidden=!jenkinsCredentialBlocked();
  const configuration=ciView.launchHost.querySelector<HTMLElement>('.ci-launch-configuration')!;
  configuration.hidden=state?.jenkinsConfigured===true&&['uiTests','qualityGates','beta'].some(kind=>!!uiAction(kind));
  return;
 }
 const family=toolForRole(block);if(family){ensureToolForm(family,host,false);return;}
 const action=uiAction(block);if(!action){host.replaceChildren(element('p',t('noActions')));return;}ensureActionForm(action,block,host);
}
function ensureActionForm(action:Action,block:Block,host:HTMLElement,compact=false){
 const signature=stableJSON([action,uiBinding(block),state?.interface?.toolDescriptions,state?.interface?.toolEffects,state?.interface?.generatorDescriptions,state?.context?.checkoutId,state?.context?.profileRevision,action.remote?state?.context:undefined,compact]);let form=formNodes.get(action.id);if(form?.signature===signature){if(form.node.parentElement!==host)host.replaceChildren(form.node);return;}
 form?.node.remove();
 const ciForm=action.remote&&['uiTests','qualityGates','beta'].includes(block);
 const savedCIDraft=ciForm?actionValues.get(action.id):undefined;
 let ciFeedback='',ciReviewError='',ciBranchError='',ciReviewing=false,ciRetryBranch:(()=>void)|undefined;
 const legacyUnconfirmed=new Set<string>();
 const unconfirmed=(parameters:Record<string,string>)=>{
  const selection=stableJSON(parameters);
  return (state?.ciUnconfirmed??[]).some(run=>run.actionID===action.id&&stableJSON(run.parameters)===selection)
   ||legacyUnconfirmed.has(selection);
 };
 const scope=ciDraftCheckout;
 const closeCI=()=>{
  if(busy)return;
  box.querySelector<HTMLElement>('.ci-branch-popover:popover-open')?.hidePopover();
  ciLaunchKind=null;renderGrid();
  ciView.launchHost.querySelector<HTMLElement>('[data-kind="'+block+'"]')?.focus({preventScroll:true});
 };
 const submitCI=async()=>{
  if(launch.disabled||busy)return;
  await perform(async()=>{
   const context=state?.context,parameters=structuredClone(values),key=stableJSON([action.id,parameters,context]);
   ciFeedback='';
   try{
    const run=await tool('run_remote_action',{actionID:action.id,parameters,context,requestID:requestID(key)}) as Run;
    if(scope!==ciDraftCheckout||stableJSON(context)!==stableJSON(state?.context))return;
    if(run.status==='unknown'||run.status==='submitting'){
     if(state?.ciUnconfirmed){
      if(!unconfirmed(parameters))state.ciUnconfirmed.push({actionID:action.id,parameters});
      await refresh(false,true);
     }else legacyUnconfirmed.add(stableJSON(parameters));
     return;
    }
    pendingIDs.delete(key);
    if(run.status==='submissionFailed'){ciFeedback=t('ci.launch.submissionRejected');return;}
    ciLaunchRun=run;ciLaunchKind=null;actionValues.delete(action.id);formNodes.delete(action.id);box.remove();
    await refresh();
   }catch(error){
    releaseRejectedRequest(key,error);
    if(scope===ciDraftCheckout)ciFeedback=error instanceof Error?error.message:t('ci.launch.unavailable');
   }
  });
 };
 const box=element('form','','action-form');box.onsubmit=event=>{event.preventDefault();if(ciForm){void submitCI();return;}if(action.presentation==='generator')void generateAction(action);else void runAction(action,!!toolForRole(block));};const values={...Object.fromEntries(action.parameters.map(p=>[p.id,p.kind==='branch'&&!p.defaultValue?state?.context?.branch??'':p.defaultValue])),...Object.fromEntries(Object.entries(actionValues.get(action.id)??{}).filter(([id])=>action.parameters.some(p=>p.id===id)))};actionValues.set(action.id,values);
 const controls=new Map<string,{wrapper:HTMLElement;input:HTMLInputElement|HTMLSelectElement;choices:string[]}>();
 const ciMessage=element('p','','ci-launch-message'),ciRetry=button(t('ci.feed.retry'),()=>{
  if(ciReviewError)void reviewCI();else ciRetryBranch?.();
 },false,'ci-secondary-action');
 const ciUnavailable=element('div','','ci-launch-unavailable');
 const fields=element('div','','ci-action-fields'),parameterPopup=element('div','','ci-branch-popover ci-action-parameters');
 const parameterTrigger=button('',()=>afterRetroPointerRelease(()=>{
  if(!parameterTrigger.isConnected||parameterTrigger.disabled)return;
  if(parameterPopup.matches(':popover-open')){parameterPopup.hidePopover();return;}
  const bounds=parameterTrigger.getBoundingClientRect();
  parameterPopup.style.left=Math.max(12,Math.min(bounds.left,innerWidth-332))+'px';
  parameterPopup.style.top=Math.max(12,Math.min(bounds.bottom+6,innerHeight-300))+'px';
  parameterPopup.showPopover();
  parameterPopup.querySelector<HTMLElement>('select, input:not([hidden]), button')?.focus();
 }),false,'ci-action-parameter');
 if(compact){
  box.classList.add('ci-action-form');parameterPopup.popover='auto';
  parameterPopup.setAttribute('role','dialog');
  parameterPopup.setAttribute('aria-label',t(block==='beta'?'ci.card.beta':block==='uiTests'?'ci.launch.plan':'ci.card.checks'));
  parameterPopup.addEventListener('toggle',()=>parameterTrigger.setAttribute('aria-expanded',String(parameterPopup.matches(':popover-open'))));
  parameterPopup.onkeydown=event=>{
   if(event.key==='Escape'&&!event.isComposing){
    event.preventDefault();event.stopPropagation();parameterPopup.hidePopover();parameterTrigger.focus({preventScroll:true});
   }
  };
  fields.append(parameterTrigger,parameterPopup);
  box.append(element('p',(state?.context?.checkoutId.split('/').at(-1)??'')+' · Jenkins','ci-action-project'),fields);
 }
 if(ciForm){box.classList.add('ci-form');if(!compact)box.append(element('h3',t('ci.launch.'+block)));ciMessage.setAttribute('role','status');ciUnavailable.append(element('h3',t('ci.launch.unavailable')),ciMessage,ciRetry);}
 const family=toolForRole(block);if(family){box.append(element('p',toolDescription(family),'muted'),element('p',(state?.context?.checkoutId.split('/').filter(Boolean).at(-1)??'')+' · '+(state?.context?.branch??''),'tools-context'));if(family!=='generation')box.append(element('p',state?.interface?.toolEffects?.[family]??t('tools.effects.'+family),'tools-effects'));else box.append(element('p',generatorDescription(({generateUI:'ui',generateModule:'module',generateFeature:'feature'} as Record<string,string>)[block]),'muted'));}
 for(const parameter of action.parameters){const choices=parameter.kind==='platform'?['ios','tvos']:parameter.choices??[];let input:HTMLInputElement|HTMLSelectElement=choices.length?element('select'):element('input');if(input instanceof HTMLSelectElement)for(const choice of choices)input.append(new Option(choice,choice));else{input.type=parameter.kind==='boolean'?'checkbox':'text';if(input.type==='checkbox')input.checked=values[parameter.id]==='true';}input.value=values[parameter.id];input.id='field-'+action.id+'-'+parameter.id;const label=element('label',parameter.title);label.htmlFor=input.id;const wrapper=element('div','','field');if(parameter.kind==='boolean'){wrapper.classList.add('toggle');wrapper.append(input,label);}else wrapper.append(label,input);
  input.oninput=()=>{values[parameter.id]=parameter.kind==='boolean'?String((input as HTMLInputElement).checked):input.value;previews.delete(action.id);update();scheduleWorkspace();};
  if(parameter.kind==='branch'&&action.remote){
   input.hidden=true;
   const trigger=remoteBranchPicker(wrapper,values[parameter.id],tool,t,branch=>{values[parameter.id]=branch;input.value=branch;update();scheduleWorkspace();},
    error=>{ciBranchError=error;update();});
   ciRetryBranch=()=>trigger.click();
  }
  if(family==='generation'&&uiBinding(block)?.fields.name===parameter.id){input.setAttribute('placeholder',t('generator.name.placeholder'));wrapper.append(element('p',t('generator.name.hint'),'muted'));input.setAttribute('aria-describedby',input.id+'-hint');wrapper.lastElementChild!.id=input.id+'-hint';}
  controls.set(parameter.id,{wrapper,input,choices});
  if(!compact)box.append(wrapper);
  else if(parameter.kind==='branch')fields.prepend(wrapper);
  else parameterPopup.append(wrapper);
 }
 if(compact)parameterPopup.append(button(t('close'),()=>{parameterPopup.hidePopover();parameterTrigger.focus({preventScroll:true});},false,'quiet'));
 const configuration=button(t('remoteReview'),()=>void configureAction(action,update),false,'quiet');if(action.remote&&!['uiTests','qualityGates','beta'].includes(block))box.append(configuration);
 const localTool=toolForRole(block),previewBox=element('div','','preview-files'),launch=button(t('run'),()=>void runAction(action,!!localTool),false,'primary');const previewButton=button(t('generator.preview'),()=>void previewGenerator(action),false,'quiet');
 if(action.presentation==='generator'){launch.textContent=t('generator.generate');launch.onclick=()=>void generateAction(action);box.append(previewButton,previewBox);}
 const readiness=element('div','','tools-readiness'),technical=element('details','','tools-technical'),technicalTitle=element('summary',t('command.details')),commandText=element('pre','','mono');technical.append(technicalTitle,commandText);if(localTool)box.append(readiness,technical);
 const taskHost=element('div','','tools-task');if(localTool)box.append(taskHost);
 const delegateButton=button(t('delegate'),()=>void delegate(action));const row=element('div','','form-bottom');
 if(ciForm){
  launch.textContent=t('ci.launch.submit');launch.onclick=()=>void submitCI();launch.dataset.action='ci-submit';
  row.append(launch);if(!compact)row.append(button(t('ci.launch.close'),closeCI,false,'ci-secondary-action'));
  box.append(ciUnavailable);
  if(!compact)box.addEventListener('keydown',event=>{if(event.key==='Escape'&&!event.isComposing&&!busy){event.preventDefault();event.stopPropagation();closeCI();}});
 }else row.append(launch,delegateButton);
 box.append(row);
 async function reviewCI(){
  if(ciReviewing||jenkinsCredentialBlocked())return;
  const context=stableJSON(state?.context);ciReviewing=true;ciReviewError='';update();
  try{
   const result=await tool('get_action_configuration',{actionID:action.id});
   if(scope!==ciDraftCheckout||context!==stableJSON(state?.context)||formNodes.get(action.id)?.node!==box)return;
   if(stableJSON(result.context)!==context)throw new Error(t('stale'));
   remoteFields.set(action.id,result.fields);
   for(const parameter of action.parameters){
    const field=result.fields[parameter.id];
    if(field&&parameter.kind!=='branch'&&(block==='beta'||savedCIDraft?.[parameter.id]===undefined))
     values[parameter.id]=field.defaultValue;
   }
   applyRemoteDefaults(action.parameters,values,result.fields);
  }catch(error){
   if(scope===ciDraftCheckout&&context===stableJSON(state?.context))ciReviewError=error instanceof Error?error.message:t('ci.launch.unavailable');
  }finally{ciReviewing=false;update();}
 }
 function update(){for(const p of action.parameters){const control=controls.get(p.id)!;control.wrapper.hidden=p.visibleWhen?Object.entries(p.visibleWhen).some(([key,value])=>values[key]!==value):false;const server=remoteFields.get(action.id)?.[p.id];if(p.kind==='choice'&&server?.choices.length&&!(control.input instanceof HTMLSelectElement)){const select=element('select');select.id=control.input.id;select.oninput=()=>{values[p.id]=select.value;previews.delete(action.id);update();scheduleWorkspace();};control.input.replaceWith(select);control.input=select;control.choices=[];}if(server&&control.input instanceof HTMLSelectElement&&stableJSON(server.choices)!==stableJSON(control.choices)){control.choices=server.choices;control.input.replaceChildren(...server.choices.map(x=>new Option(x,x)));control.input.value=values[p.id];}control.input.disabled=busy;const branchTrigger=control.wrapper.querySelector<HTMLButtonElement>('.ci-branch-trigger');if(branchTrigger)branchTrigger.disabled=busy||stale;}
  configuration.disabled=busy||stale||!state?.jenkinsConfigured;configuration.textContent=t(remoteFields.has(action.id)?'remoteRefresh':'remoteReview');
  let valid=!!state?.context&&!stale&&!busy&&action.parameters.every(p=>p.visibleWhen&&Object.entries(p.visibleWhen).some(([k,v])=>values[k]!==v)||!p.required||!!values[p.id]);if(action.remote)valid=valid&&remoteFields.has(action.id)&&!!state?.jenkinsConfigured;
  if(localTool){const configuration=toolConfiguration(action),signature=stableJSON(configuration);if(readiness.dataset.signature!==signature){readiness.dataset.signature=signature;readiness.replaceChildren();if(!configuration)readiness.append(element('p',t('loading'),'muted'));else if(configuration.missing.length)readiness.append(element('p',t('tools.unavailable')+' '+configuration.missing.join(', '),'error'),button(t('tools.settings'),()=>{settingsOpen=true;render();},false,'quiet'));}if(!configuration||configuration.missing.length)valid=false;commandText.textContent=configuration?.command??t('tools.command.unavailable');const effects=box.querySelector('.tools-effects');if(effects&&configuration?.effectsKey)effects.textContent=state?.interface?.toolEffects?.[toolForAction(action)??'']??t(configuration.effectsKey);
   const current=currentToolTask(localTool);if(toolBusy(localTool))valid=false;renderToolTask(taskHost,localTool);
  }
  const reviewedPreview=previews.get(action.id);if(action.presentation==='generator'){const nameField=uiBinding(block)?.fields.name,nameValid=!nameField||/^[A-Z][A-Za-z]{0,49}$/.test(values[nameField]??'');valid=valid&&nameValid&&!!reviewedPreview?.plan&&reviewedPreview.fingerprint===stableJSON([values,state?.context])&&reviewedPreview.plan.files.length>0&&reviewedPreview.plan.files.every(f=>!f.exists);const signature=stableJSON(reviewedPreview?.plan??!!reviewedPreview);if(previewBox.dataset.signature!==signature){previewBox.dataset.signature=signature;previewBox.replaceChildren();if(reviewedPreview?.plan){previewBox.append(element('p',String(reviewedPreview.plan.files.length)+' '+t('generator.files')));for(const file of reviewedPreview.plan.files){const row=element('div','','tools-preview-file');row.append(element('span',(file.exists?'! ':'+ ')+file.path,'mono'));if(file.exists)row.append(element('p',t('generator.file.exists'),'error'));previewBox.append(row);}}else if(reviewedPreview)previewBox.append(element('p',t('generator.waiting'),'muted'));}previewButton.disabled=!nameValid||busy||stale||!state?.context||!!localTool&&(toolBusy(localTool)||!toolConfiguration(action)||!!toolConfiguration(action)?.missing.length)||!action.parameters.every(p=>!p.required||!!values[p.id]);}
  if(ciForm){
   const readError=jenkinsCredentialBlocked()?'':ciReviewError||ciBranchError;
   const feedback=unconfirmed(values)?t('ci.launch.submissionUnknown'):ciFeedback;
   ciUnavailable.hidden=!feedback&&!readError;ciMessage.textContent=feedback||readError;
   ciUnavailable.querySelector('h3')!.hidden=!readError;
   ciRetry.hidden=!readError;ciRetry.disabled=ciReviewing||busy;
   for(const p of action.parameters){
    const control=controls.get(p.id)!;control.input.disabled=busy||ciReviewing;
    if(control.input instanceof HTMLInputElement&&control.input.type==='checkbox')control.input.checked=values[p.id]==='true';
    else if(p.kind!=='branch'&&control.input.value!==values[p.id])control.input.value=values[p.id];
   }
   launch.textContent=t(busy&&(ciLaunchKind===block||compact)?'ci.launch.submitting':'ci.launch.submit');
   if(compact){
    const plan=uiBinding(block)?.fields.plan,checks=action.parameters.filter(p=>p.kind==='boolean');
    const parameterTitle=block==='beta'?t('ci.card.beta'):block==='uiTests'
     ?t('ci.card.plan')+' · '+(plan?values[plan]??'—':'—')
     :t('ci.card.gates').replace('%d',String(checks.filter(p=>values[p.id]==='true').length)).replace('%d',String(checks.length));
    parameterTrigger.textContent=parameterTitle+' ⌄';
    parameterTrigger.disabled=busy||ciReviewing||!remoteFields.has(action.id);
    fields.querySelectorAll<HTMLButtonElement>('.ci-branch-trigger').forEach(trigger=>trigger.disabled=busy);
    const upload=controls.get(uiBinding(block)?.fields.upload??'')?.input;
    if(block==='beta'&&upload instanceof HTMLSelectElement)for(const option of Array.from(upload.options)){
     if(['TRUE','FALSE'].includes(option.value.toUpperCase())){
      const title=t(option.value.toUpperCase()==='TRUE'?'ci.launch.enabled':'ci.launch.disabled');
      if(option.text!==title)option.text=title;
     }
    }
   }
   if(block==='beta'&&!compact)for(const parameter of action.parameters){
    if(parameter.kind==='branch')continue;
    const control=controls.get(parameter.id)!;
    let value=control.wrapper.querySelector<HTMLElement>('.ci-beta-value');
    if(!value){value=element('p','','ci-beta-value');control.wrapper.replaceChildren(value);}
    const field=Object.entries(uiBinding(block)?.fields??{}).find(([,id])=>id===parameter.id)?.[0];
    const raw=values[parameter.id]??'';
    const displayed=field==='upload'?t(raw.toUpperCase()==='TRUE'?'ci.launch.enabled':'ci.launch.disabled'):field==='rebase'&&!raw?t('ci.launch.none'):raw||'—';
    value.textContent=parameter.title+' · '+displayed;
   }
  }
  launch.disabled=!valid||ciReviewing||ciForm&&(unconfirmed(values)||jenkinsCredentialBlocked());delegateButton.disabled=!state?.context||busy||!preview&&!canSend();
 }
 form={signature,node:box,update};formNodes.set(action.id,form);host.replaceChildren(box);update();
 if(ciForm&&!remoteFields.has(action.id))void reviewCI();
}
async function configureAction(action:Action,update:()=>void){await perform(async()=>{const result=await tool('get_action_configuration',{actionID:action.id});if(stableJSON(result.context)!==stableJSON(state?.context))throw new Error(t('stale'));remoteFields.set(action.id,result.fields);const values=actionValues.get(action.id)!;for(const id of applyRemoteDefaults(action.parameters,values,result.fields)){const input=formNodes.get(action.id)?.node.querySelector<HTMLInputElement|HTMLSelectElement>('#field-'+action.id+'-'+id);if(input){input.value=values[id];if(input instanceof HTMLInputElement&&input.type==='checkbox')input.checked=values[id]==='true';}}update();scheduleWorkspace();});}
async function delegate(action:Action){await perform(async()=>{const parameters=actionValues.get(action.id)??{};let message=t('delegate.prompt')+'\n'+stableJSON({actionID:action.id,parameters,context:state?.context,operation:action.presentation==='generator'?'preview_generator → get_generator_preview → generate_files (expectedDigest)':action.remote?'run_remote_action':'run_local_action'});if(!preview)await transport.sendMessage(message);else fixtureSentMessage=message;notice=t('sent');});}
async function previewGenerator(action:Action){await perform(async()=>{const parameters=actionValues.get(action.id)!;const fingerprint=stableJSON([parameters,state?.context]),key='preview:'+action.id+':'+fingerprint;const result=await tool('panel_preview_generator',{actionID:action.id,parameters,context:state?.context,requestID:requestID(key)});pendingIDs.delete(key);previews.set(action.id,{taskID:result.id,fingerprint});await refresh();if(!toolForAction(action))selectItem('task',result.id);});}
async function generateAction(action:Action){const family=toolForAction(action),current=family?currentToolTask(family):undefined;if(family&&toolBusy(family))return;await perform(async()=>{const reviewed=previews.get(action.id);if(!reviewed?.plan||reviewed.fingerprint!==stableJSON([actionValues.get(action.id),state?.context]))throw new Error(t('generator.review'));const parameters={...actionValues.get(action.id),expectedDigest:reviewed.plan.digest},key=stableJSON([action.id,parameters,state?.context]);try{const result=await tool('panel_generate',{actionID:action.id,parameters,context:state?.context,requestID:requestID(key)});pendingIDs.delete(key);if(!toolForAction(action))selection={type:'task',id:result.id};previews.delete(action.id);await refresh();}catch(e){releaseRejectedRequest(key,e);throw e;}});}
let checkingPreviews=false;
async function updatePreviews(){if(checkingPreviews)return;checkingPreviews=true;try{for(const [id,reviewed]of previews){if(reviewed.plan)continue;const task=state?.tasks.find(t=>t.id===reviewed.taskID);if(task?.status==='succeeded'){const result=await tool('panel_get_preview',{taskID:reviewed.taskID});if(previews.get(id)===reviewed&&result.plan){reviewed.plan=result.plan;formNodes.get(id)?.update();}}else if(task&&['failed','cancelled','interrupted'].includes(task.status)){previews.delete(id);formNodes.get(id)?.update();}}}finally{checkingPreviews=false;}}
// Settings commands route through Mimic's native dialogs; only their presentation is local.
let setupPending=false,setupError='';
async function setup(operation:string){
 if(operation==='appearance'){
  appearancePicker.update(appearanceState.snapshot);
  chrome.showAppearance(appearancePicker.host);
  return;
 }
 if(setupPending||busy||stale||state?.profileImport?.importing)return;
 const checkout=state?.context?.checkoutId;
 setupPending=true;setupError='';render();
 try{
  const result=await tool('panel_setup',{operation});
  if(operation==='notifications'&&result?.done===false)setupError=t('setup.notificationsDenied');
  await refresh(true);
 }catch(error){
  if(operation==='profile'||operation==='notifications'||checkout===state?.context?.checkoutId)
   setupError=error instanceof Error?error.message:t('error');
 }finally{
  setupPending=false;render();
 }
}
/** Keep live regions and their close button mounted across poll and theme updates. */
function renderNotices(){
 const error=feedback.message(stale),updating=!!state?.lifecycle?.updateReserved;
 const message=updating?t('panel.feedback.updating'):[error,stale?t('stale'):'',notice].filter(Boolean).join(' · ');
 const task=taskFeedback.message();
 if(taskStatus.textContent!==task)taskStatus.textContent=task;
 if(feedbackMessage.textContent!==message)feedbackMessage.textContent=message;
 feedbackRow.dataset.tone=updating?'neutral':error||stale?'error':'neutral';
 feedbackDismiss.hidden=!error||updating;
 taskStatus.hidden=!task;feedbackRow.hidden=!message;
}
function render(){
 if(!diagnostic)updateDiagnosticEditor();
 root.setAttribute('aria-busy',String(busy));renderNotices();
 if(!state){contextLabel.textContent=t('loading');workStatus.textContent='';return;}
 installWorkspace(state);
 const active=[...state.tasks.map(t=>({...t,type:'task' as const})),...(state.builds??[]).map(item=>({...item,title:t((item as BuildRecord).actionKey??'operation.'+item.parameters.operation),type:'build' as const}))].find(t=>['running','preparing'].includes(t.status));
 const project=state.context?.checkoutId.split('/').pop()??t('noCheckout'),xcode=state.context?.xcode.split('/').find(p=>p.endsWith('.app'))??t('build.chooseXcode');const contextText=[project,state.context?.branch,xcode].filter(Boolean).join(' · ');
 middleText(contextLabel,contextText);setTooltip(contextLabel, contextText);contextLabel.disabled=busy||!!state.checkoutLocked;branchSwitchPanel.update(state,busy);workStatus.textContent=active?t(active.needsInput?'notification.input':active.status):state.progress??t('ready');
 const records=[...state.tasks.map(item=>({...item,type:'task' as const})),...(state.builds??[]).map(item=>({...item,type:'build' as const})),...state.runs.map(item=>({...item,type:'run' as const,title:item.branch}))].sort((a,b)=>b.createdAt.localeCompare(a.createdAt));
 const activity=records.find(item=>'needsInput'in item&&item.needsInput)??records.find(item=>['running','preparing','queued','triggering','pending'].includes(item.status))??(records[0]&&['failed','interrupted','unknown','submissionFailed'].includes(records[0].status)?records[0]:null);
 chrome.update({profileImport:state.profileImport,setupPending,setupError,delivery:state.delivery,retro:isRetro(panelAppearance),context:state.context,busy,locked:!!state.checkoutLocked,stale,editing:!!editLayout,rebase:!!state.branchRebase,branchOperation:state.branchSwitch,catalogOpen,historyOpen,activity,progress:state.progress,needsBinding:state.needsBinding});
 toolbar.classList.toggle('layout-editing',!!editLayout);
 panelAbout.update(state.delivery);
 const contextSignature=stableJSON([state.context,state.delivery,settingsOpen]);
 if(contextDetail.dataset.text!==contextSignature){contextDetail.dataset.text=contextSignature;contextDetail.replaceChildren(element('summary',t('context.details')),element('p',[state.context?.checkoutId,state.context?.sha,state.context?.xcode,state.context?.profileRevision].filter(Boolean).join('\n'),'mono'));if(state.needsBinding)contextDetail.append(button(t('binding.request'),()=>void perform(requestBinding)));if(settingsOpen||!state.context||!state.actions.length){const row=element('div','','row');for(const operation of ['profile','xcode','target','credentials','notifications','appearance'])row.append(button(t('setup.'+operation),()=>void setup(operation),operation!=='appearance'&&(busy||!['profile','notifications'].includes(operation)&&!state.context)));row.append(button(t('branch.local'),()=>void loadBranches(),busy||!state.context));contextDetail.append(row);if(settingsOpen)contextDetail.append(panelAbout.host);contextDetail.open=true;}}
 const toolbarSignature=stableJSON([!!editLayout,busy,layoutConflict]);
 if(toolbar.dataset.signature!==toolbarSignature){
  toolbar.dataset.signature=toolbarSignature;
  if(editLayout){
   const addButton=button(t('layout.add'),togglePlacementCatalog,busy,'placement-trigger');
   addButton.setAttribute('aria-haspopup','dialog');
   addButton.setAttribute('aria-expanded','false');
   toolbar.replaceChildren(addButton,button(t('layout.reset'),()=>{editLayout=standard();renderGrid();},busy),
    button(t('layout.cancel'),cancelEdit,busy),button(t('layout.done'),()=>void finishEdit(),busy||layoutConflict,'primary'));
   if(layoutConflict){
    const recovery=element('div','','placement-conflict');
    const status=element('p',t('layout.catalog.conflict'));status.setAttribute('role','alert');
    recovery.append(status,button(t('layout.catalog.reload'),()=>void loadSavedLayout(),busy));
    toolbar.append(recovery);
   }
  }else toolbar.replaceChildren(button(t('newAction'),()=>{catalogOpen=!catalogOpen;renderCatalog();}),
   button(t('history'),()=>{historyOpen=!historyOpen;renderHistory();}),button(t('settings'),()=>{settingsOpen=!settingsOpen;render();}),
   button(t('layout.edit'),beginEdit));
 }
 macroPreviewPanel.update(state.macroPreview);
 renderCatalog();renderGrid();renderHistory();contextDetail.querySelectorAll<HTMLButtonElement>('[data-action=branch-switch]').forEach(button=>button.disabled=busy||!!state?.checkoutLocked||!button.parentElement?.querySelector('select')?.value);const waiting=state.queue?.filter(t=>t.context?.checkoutId!==state?.context?.checkoutId)??[];queueHost.textContent=waiting.length?t('queue.other')+' '+waiting.length:'';renderSimulatorRecovery();void updatePreviews();
}
async function switchBranch(branch:string){
 if(!branch||!state?.context||state.checkoutLocked||stale)return;
 await perform(async()=>{
  const context=state?.context,key=stableJSON(['branch',branch,context]);
  try{
   await tool('panel_switch_branch',{branch,context,requestID:requestID(key)});
   pendingIDs.delete(key);
   if(stableJSON(context)===stableJSON(state?.context))chrome.closeBranches();
   await refresh();
  }
  catch(error){releaseRejectedRequest(key,error);if(stableJSON(context)!==stableJSON(state?.context)||!chrome.showBranchError(error instanceof Error?error.message:t('error')))throw error;}
 });
}
async function loadBranches(){
 if(!state?.context||state.checkoutLocked||!chrome.toggleBranches())return;
 await requestBranches();
}
async function requestBranches(){
 if(!state?.context||state.checkoutLocked||stale)return;
 const context=stableJSON(state.context),revision=chrome.beginBranchLoad();
 const isCurrent=()=>context===stableJSON(state?.context);
 let cached:BranchChoice[];
 try{
  const result:{branches:string[];branchChoices?:BranchChoice[]}=await tool('panel_branches');
  cached=result.branchChoices??result.branches.map(id=>({
   id,name:id.replace(/^refs\/remotes\/origin\//,''),isRemote:id.startsWith('refs/remotes/origin/')
  }));
 }catch(error){
  if(isCurrent())chrome.setBranches(revision,[],error instanceof Error?error.message:t('branch.picker.loadError'));
  return;
 }
 const local=cached.filter(branch=>!branch.isRemote);
 if(!isCurrent()||!chrome.setBranches(revision,local,'',true))return;
 const names=new Set(local.map(branch=>branch.name));
 try{
  const result:{branchChoices?:BranchChoice[]}=await tool('panel_branches',{origin:true});
  if(isCurrent())chrome.setBranches(revision,local.concat((result.branchChoices??[]).filter(branch=>branch.isRemote&&!names.has(branch.name))));
 }catch{
  if(isCurrent())chrome.setBranches(revision,local.concat(cached.filter(branch=>branch.isRemote&&!names.has(branch.name))),t('branch.picker.originUnavailable'));
 }
}
// MARK: - Tile placement and action catalog
function closePlacementCatalog(restoreFocus=true){
 if(!placementCatalog.matches(':popover-open'))return;
 placementCatalog.hidePopover();
 if(restoreFocus)placementTrigger?.focus({preventScroll:true});
}
function togglePlacementCatalog(){
 if(placementCatalog.matches(':popover-open')){closePlacementCatalog();return;}
 placementTrigger=toolbar.querySelector<HTMLButtonElement>('.placement-trigger');
 afterRetroPointerRelease(()=>{
  if(!editLayout||busy||placementCatalog.matches(':popover-open'))return;
  placementSearch.value='';
  placementCatalog.showPopover();
  renderPlacementCatalog();
  placementSearch.focus({preventScroll:true});
 });
}
function renderPlacementCatalog(){
 if(!placementCatalog.matches(':popover-open'))return;
 if(!editLayout){closePlacementCatalog(false);return;}
 const used=new Set(editLayout.rows.flatMap(row=>row.slots));
 const available=availableBlocks().filter(block=>!used.has(block));
 const query=placementSearch.value.trim().toLocaleLowerCase();
 const results=available.map(block=>({block,title:blockTitle(block)}));
 const signature=stableJSON([results,query,busy]);
 if(placementResults.dataset.signature!==signature){
  placementResults.dataset.signature=signature;
  const matches=results.filter(item=>item.title.toLocaleLowerCase().includes(query));
  placementResults.replaceChildren(...matches.map(({block,title})=>{
   const row=element('div','','placement-option');
   const action=button(t('layout.catalog.add'),()=>{
    if(!editLayout||busy)return;
    edit(next=>add(next,block),block);
    renderPlacementCatalog();
    if(placementSearch.hidden)placementHeading.querySelector('button')?.focus();
    else placementSearch.focus({preventScroll:true});
   },busy);
   action.setAttribute('aria-label',t('layout.catalog.add')+' '+title);
   row.append(element('span',title),action);
   return row;
  }));
  placementViewport.hidden=matches.length===0;
  placementSearch.hidden=available.length===0;
  placementStatus.hidden=matches.length!==0;
  placementStatus.textContent=t(available.length?'layout.catalog.noResults':'layout.catalog.allAdded');
  if(placementSearch.hidden&&placementCatalog.contains(document.activeElement))placementHeading.querySelector('button')?.focus();
 }
 placementRail.update();
}
function renderCatalog(){
 renderPlacementCatalog();
 catalogHost.hidden=!catalogOpen;if(!catalogOpen)return;
 const signature=stableJSON([!!editLayout,currentLayout().rows,state?.actions.map(a=>a.id),state?.simulator?.visible,state?.macroPilot?.profileID]);
 if(catalogHost.dataset.signature===signature)return;catalogHost.dataset.signature=signature;
 catalogHost.replaceChildren(element('h2',t('catalog')));
 for(const block of availableBlocks()){
  if((editLayout||block==='cleanup'||block==='macros'||block==='ai')&&currentLayout().rows.some(r=>r.slots.includes(block)))continue;
  catalogHost.append(button(blockTitle(block),()=>{
   if((block==='cleanup'||block==='macros'||block==='ai')&&!editLayout)beginEdit();
   if(editLayout)edit(l=>add(l,block));else openBlock(block);
  },false,'tool-choice'));
 }
}
// MARK: - Inline history
type HistoryRow={host:HTMLElement;button:HTMLButtonElement;title:HTMLElement;context:HTMLElement;mark:HTMLElement;status:HTMLElement;duration:HTMLElement;time:HTMLTimeElement;chevron:HTMLElement};
type HistoryDetails={key:string;host:HTMLElement;update:(item:HistoryItem)=>void;terminal?:PrivateTerminal};
const historyViewport=element('div','','history-viewport retro-native-scroll');
const historyList=element('div','','history-list');
const historyEmpty=element('div','','history-empty');
const historyHeading=element('h2',t('history'));
const historyRail=new RetroScrollbar(historyViewport);
historyHeading.id='mimic-history-heading';
historyViewport.setAttribute('role','region');historyViewport.setAttribute('aria-labelledby',historyHeading.id);
historyViewport.tabIndex=0;
historyEmpty.append(element('strong',t('emptyTasks')),element('p',t('history.empty.detail')));
historyViewport.append(historyHeading,historyList,historyEmpty);
historyHost.classList.add('retro-scroll-container');
historyHost.append(historyViewport,historyRail.rail);
const historyRows=new Map<string,HistoryRow>();
let pinnedHistoryKey:string|null=null;
let historyDetails:HistoryDetails|null=null;
let bootstrapHistoryTerminal:PrivateTerminal|null=null;
let bootstrapHistoryID:string|null=null;
let bootstrapHistoryDetail:HTMLElement|null=null;

function historyKey(item:HistorySelection){return item.type+':'+item.id;}
function historyDetailID(item:HistorySelection){
 return item.type==='task'&&state?.tasks.some(task=>task.id===item.id&&task.bootstrap)
  ?'bootstrap-history-'+item.id:'history-'+item.type+'-'+item.id;
}
function isSelected(item:HistorySelection){return selection?.type===item.type&&selection.id===item.id;}
function historyElapsed(item:HistoryItem){
 if(item.type==='run')return '';
 if(item.type==='build'&&item.startedAt&&item.duration!=null&&!['running','preparing','queued'].includes(item.status)){
  const seconds=Math.max(0,Math.floor(item.duration));
  return String(Math.floor(seconds/60)).padStart(2,'0')+':'+String(seconds%60).padStart(2,'0');
 }
 const duration=elapsed(item.status==='preparing'&&item.startedAt?{...item,status:'running'}:item);
 return duration?duration.padStart(5,'0'):'';
}
function updateHistoryClocks(){
 for(const item of [...state!.tasks.map(task=>({...task,type:'task' as const})),...(state!.builds??[]).map(build=>({...build,type:'build' as const}))]){
  if(item.status==='running'||item.status==='preparing'){
   const clock=historyRows.get(historyKey(item))?.duration;
   if(clock)clock.textContent=historyElapsed(item);
  }
 }
}
function createHistoryRow(item:HistoryItem):HistoryRow{
 const {type,id}=item,host=element('div','','history-row');
 if(item.type==='task'&&item.bootstrap)host.classList.add('bootstrap-history-row');
 const toggle=button('',()=>{
  if(isSelected({type,id})){
   selection=null;diagnostic=null;render();scheduleWorkspace();void syncContext();
  }else selectItem(type,id,false);
 },false,'item');
 const title=element('span','','item-title'),context=element('span','','item-sub');
 const mark=element('span','','item-mark');mark.setAttribute('aria-hidden','true');
 const meta=element('span','','item-meta'),label=status(item.status),duration=element('span','','item-duration'),time=element('time','','item-timing');
 const chevron=element('span','','item-chevron');chevron.setAttribute('aria-hidden','true');
 const timing=element('span','','item-clock');timing.append(duration,time);
 meta.append(label,timing);toggle.append(mark,title,context,meta,chevron);host.append(toggle);
 return {host,button:toggle,title,context,mark,status:label,duration,time,chevron};
}

function historyTone(value:string){
 if(['succeeded','success'].includes(value))return 'success';
 if(['failed','failure','interrupted','unknown','submissionFailed'].includes(value))return 'error';
 if(['queued','running','preparing','triggering','pending','submitting'].includes(value))return 'active';
 return 'muted';
}

function buildHistoryContext(item: Build){
 return (item.parameters.configuration||item.destinationName)
  ?[item.parameters.configuration,item.destinationName].filter(Boolean).join(' · ')
  :item.parameters.workspaceTab;
}

function renderHistory(){
 historyHost.hidden=!historyOpen;
 if(!historyOpen){hideHistoryDetails();return;}
 const records:HistoryItem[]=[
  ...state!.tasks.map(task=>({...task,type:'task' as const})),
  ...(state!.builds??[]).map(build=>({...build,type:'build' as const})),
  ...state!.runs.map(run=>({...run,type:'run' as const})),
 ];
 records.sort((a,b)=>b.createdAt.localeCompare(a.createdAt));
 const selected=records.find(isSelected);
 const visible=records.slice(0,100);
 if(selected&&!visible.includes(selected))pinnedHistoryKey=historyKey(selected);
 const pinned=records.find(item=>historyKey(item)===pinnedHistoryKey);
 if(pinned&&!visible.includes(pinned))visible.splice(99,1,pinned);
 historyEmpty.hidden=visible.length>0;
 const ids=new Set(visible.map(historyKey));
 for(const [key,row]of historyRows)if(!ids.has(key)){row.host.remove();historyRows.delete(key);}
 for(const [index,item]of visible.entries()){
  const key=historyKey(item);
  let row=historyRows.get(key);
  if(!row){row=createHistoryRow(item);historyRows.set(key,row);}
  const expanded=isSelected(item);
  row.button.setAttribute('aria-expanded',String(expanded));
  row.button.setAttribute('aria-controls',historyDetailID(item));
  row.title.textContent=item.type==='run'?item.branch:item.type==='build'
   ?[t(item.actionKey??'operation.'+item.parameters.operation),item.parameters.scheme].filter(Boolean).join(' · '):item.title;
  const tone=historyTone(item.status);
  row.host.dataset.tone=tone;
  row.mark.textContent=tone==='success'?'✓':tone==='error'?'!':'○';
  row.status.textContent=t(item.status);
  row.context.textContent=item.type==='run'?[item.plan,item.pipelineID?('#'+item.pipelineID):''].filter(Boolean).join(' · ')
   :(item.type==='build'?buildHistoryContext(item):'')||[item.context.checkoutId.split('/').filter(Boolean).at(-1),item.context.branch].filter(Boolean).join(' · ');
  row.context.hidden=!row.context.textContent;
  if(item.type!=='run')setTooltip(row.context, item.context.checkoutId+' · '+item.context.branch);
  row.duration.textContent=historyElapsed(item);
  if(row.time.dateTime!==item.createdAt){
   row.time.textContent=new Date(item.createdAt).toLocaleTimeString('ru-RU',{hour:'2-digit',minute:'2-digit'});
   row.time.dateTime=item.createdAt;setTooltip(row.time,date(item.createdAt));
  }
  row.chevron.textContent=expanded?'⌄':'›';
  if(historyList.children[index]!==row.host)historyList.insertBefore(row.host,historyList.children[index]??null);
 }
 renderHistoryDetails(selected);
 historyRail.update();
}

function renderBootstrapHistory(task:LocalTask){
 const wrapper=historyRows.get(historyKey({type:'task',id:task.id}))?.host;
 if(!wrapper){bootstrapHistoryTerminal?.setVisibility(false);return;}
 if(bootstrapHistoryID!==task.id||!bootstrapHistoryDetail){
  if(bootstrapHistoryDetail)void disposeBootstrapHistory();
  bootstrapHistoryID=task.id;
  const detail=element('section','','bootstrap-history-details');detail.id='bootstrap-history-'+task.id;detail.setAttribute('aria-label',t('task.details'));
  const step=element('p','','bootstrap-history-step'),progress=element('progress','','bootstrap-progress');progress.max=1;progress.setAttribute('aria-label',t('bootstrap.progress.label'));
  const count=element('p','','bootstrap-history-count');
  const stages=element('div','','bootstrap-stages'),failure=element('p','','bootstrap-error error');
  const terminal=new PrivateTerminal(tool,showError,{waiting:t('bootstrap.terminal.waiting'),unavailable:t('noOutput')});bootstrapHistoryTerminal=terminal;
  const footer=element('div','','bootstrap-details-footer'),actions=element('div','','bootstrap-history-actions');
  const cancel=button(t('cancel'),()=>void perform(async()=>{await tool('cancel_local_task',{taskID:task.id});await refresh();}));cancel.dataset.action='cancel';
  const analyzeButton=button(t('analyze'),()=>void analyze(task.id),false,'primary');analyzeButton.dataset.action='analyze';
  const repeat=button(t('bootstrap.history.repeat'),()=>void perform(async()=>{
   const context=state?.context;if(!context)return;
   const key='bootstrap-repeat:'+stableJSON([task.id,context]);
   try{await tool('panel_repeat_bootstrap',{taskID:task.id,context,requestID:requestID(key)});}
   catch(error){releaseRejectedRequest(key,error);throw error;}
   pendingIDs.delete(key);
   await refresh();
  }));repeat.dataset.action='repeat';
  const secret=button(t('terminal.secret'),()=>void perform(async()=>{await tool('panel_secret_input',{taskID:task.id});}));secret.dataset.action='secret';
  const retry=button(t('bootstrap.retry'),()=>void perform(async()=>{await tool('panel_bootstrap_control',{taskID:task.id,operation:'retry'});await refresh();}));retry.dataset.action='retry';
  const activate=button(t('bootstrap.activateXcode'),()=>void perform(async()=>{await tool('panel_bootstrap_control',{taskID:task.id,operation:'activateXcode'});await refresh();}));activate.dataset.action='activate';
  actions.append(retry,activate,cancel,secret,analyzeButton,repeat);
  const technical=element('details','','bootstrap-technical');technical.append(element('summary',t('task.technical')),element('p','','mono'));
  footer.append(actions,technical);detail.append(step,progress,count,stages,failure,terminal.host,footer,element('div','','bootstrap-history-diagnostic'));bootstrapHistoryDetail=detail;
  void terminal.attach(task.id).catch(showError);
 }
 const detail=bootstrapHistoryDetail,terminal=bootstrapHistoryTerminal!,bootstrap=task.bootstrap!;
 const live=['queued','running'].includes(task.status),running=task.status==='running',blocked=bootstrap.phase==='blocked',failed=['failed','interrupted'].includes(task.status);
 if(detail.parentElement!==wrapper)wrapper.append(detail);detail.hidden=false;
 detail.dataset.failed=String(task.status==='failed');detail.dataset.terminalAvailable=String(task.terminalAvailable);
 const step=detail.querySelector<HTMLElement>('.bootstrap-history-step')!;
 step.textContent=running?task.progress??t('bootstrap.phase.running'):task.status==='queued'?t('bootstrap.phase.'+bootstrap.phase):'';step.hidden=!step.textContent;
 const progress=detail.querySelector<HTMLProgressElement>('progress')!;
 if(bootstrap.fraction>0)progress.value=bootstrap.fraction;else progress.removeAttribute('value');
 progress.hidden=!running;
 const count=detail.querySelector<HTMLElement>('.bootstrap-history-count')!;
 count.hidden=!(running&&bootstrap.resolvedSteps&&bootstrap.totalSteps);
 count.textContent=count.hidden?'':t('bootstrap.progress.steps').replace('%d',String(bootstrap.resolvedSteps)).replace('%d',String(bootstrap.totalSteps));
 const stages=detail.querySelector<HTMLElement>('.bootstrap-stages')!;stages.hidden=!running;
 const stageSignature=stableJSON(task.bootstrap);if(stages.dataset.signature!==stageSignature){stages.dataset.signature=stageSignature;stages.replaceChildren(...(task.bootstrap?.stages??[]).map(stage=>element('span',(task.bootstrap?.completedStages?.includes(stage)?'✓ ':task.bootstrap?.currentStage===stage?'◉ ':'○ ')+t('stage.short.'+stage))));}
 const failure=detail.querySelector<HTMLElement>('.bootstrap-error')!;failure.textContent=cleanFragment(task.error??'',8192);setTooltip(failure, failure.textContent);failure.hidden=!failure.textContent;
 const actions={retry:blocked,activate:blocked,cancel:live,secret:running,analyze:failed,repeat:!live&&!!bootstrap.canRepeat};
 for(const [name,visible] of Object.entries(actions)){
  const node=detail.querySelector<HTMLButtonElement>('[data-action='+name+']')!;node.hidden=!visible;
  if(name==='cancel')node.textContent=t(running?'stop':'cancel');
  node.disabled=busy||(name==='cancel'&&!task.canCancel)||(name==='analyze'&&!task.diagnosticAvailable)||
   (name==='repeat'&&(stale||!!state?.checkoutLocked||!state?.context||state.tasks.some(other=>other.bootstrap&&['queued','running'].includes(other.status))));
  if(name==='repeat')node.classList.toggle('primary',!failed);
 }
 detail.querySelector('.bootstrap-technical p')!.textContent=[task.context.checkoutId,task.context.branch,task.context.sha,task.context.xcode].join('\n');
 terminal.setTaskStatus(task.status);terminal.setBootstrapPlaceholder(bootstrapPlaceholderLabels,task.bootstrap!.platform);terminal.setBootstrapPresentation(12,bootstrapDarkTheme(),matchMedia('(prefers-contrast: more)').matches,panelAppearance);if(terminal.host.inert)terminal.setVisibility(true);
 const editorHost=detail.querySelector<HTMLElement>('.bootstrap-history-diagnostic')!;
 if(diagnostic&&diagnosticSource==='history'&&diagnostic.task.id===task.id){const editor=diagnosticEditor();if(editor.parentElement!==editorHost)editorHost.replaceChildren(editor);}else editorHost.replaceChildren();
}

function hideHistoryDetails(){
 if(historyDetails){historyDetails.host.hidden=true;historyDetails.terminal?.setVisibility(false);}
 if(bootstrapHistoryDetail)bootstrapHistoryDetail.hidden=true;
 bootstrapHistoryTerminal?.setVisibility(false);
}

function renderHistoryDetails(item:HistoryItem|undefined){
 if(!item){
  hideHistoryDetails();
  if(historyDetails&&!historyRows.has(historyDetails.key))void disposeHistoryDetails();
  if(bootstrapHistoryID&&!historyRows.has('task:'+bootstrapHistoryID))void disposeBootstrapHistory();
  return;
 }
 if(item.type==='task'&&item.bootstrap){
  if(historyDetails)void disposeHistoryDetails();
  renderBootstrapHistory(item);
  return;
 }
 if(bootstrapHistoryDetail)bootstrapHistoryDetail.hidden=true;
 bootstrapHistoryTerminal?.setVisibility(false);
 const key=historyKey(item);
 if(historyDetails?.key!==key){
  if(historyDetails)void disposeHistoryDetails();
  historyDetails=item.type==='run'?createRunHistoryDetails(item):createActivityHistoryDetails(item);
 }
 const detail=historyDetails,row=historyRows.get(key)!;
 if(detail.host.parentElement!==row.host)row.host.append(detail.host);
 detail.host.hidden=false;detail.update(item);
}

function disposeHistoryDetails(){
 const detail=historyDetails;historyDetails=null;detail?.host.remove();
 return detail?.terminal?.dispose();
}
function disposeBootstrapHistory(){
 const terminal=bootstrapHistoryTerminal;bootstrapHistoryTerminal=null;bootstrapHistoryID=null;
 bootstrapHistoryDetail?.remove();bootstrapHistoryDetail=null;
 return terminal?.dispose();
}
function historyDetailHost(item:HistoryItem){
 const host=element('section','','history-details');
 host.id=historyDetailID(item);host.setAttribute('aria-label',t('task.details'));
 return host;
}

function createRunHistoryDetails(run:Run&{type:'run'}):HistoryDetails{
 const host=historyDetailHost(run),links=element('div','','links'),error=element('p','','error'),jobs=element('div','','jobs');
 host.append(links,error,jobs);
 return {key:historyKey(run),host,update(item){
  if(item.type!=='run')return;
  const urls=stableJSON([item.jenkinsURL,item.gitlabURL,item.allureURL]);
  if(links.dataset.signature!==urls){
   links.dataset.signature=urls;
   links.replaceChildren(...[link('Jenkins',item.jenkinsURL),link('GitLab',item.gitlabURL),link('Allure',item.allureURL)].filter(a=>a!==null));
  }
  links.hidden=!links.childElementCount;
  error.textContent=item.error??'';error.hidden=!error.textContent;
  const signature=stableJSON(item.jobs);
  if(jobs.dataset.signature!==signature){
   jobs.dataset.signature=signature;
   jobs.replaceChildren(...item.jobs.map(job=>{
    const row=element('p',job.name+' · '+t(job.status));row.dataset.tone=historyTone(job.status);return row;
   }));
  }
  jobs.hidden=!item.jobs.length;
 }};
}

async function analyzeHistoryBuild(id:string){
 await perform(async()=>{
  const captured=stableJSON(state?.context);
  const result=await tool('get_build_diagnostic',{activityID:id});
  if(captured!==stableJSON(state?.context)||!isSelected({type:'build',id}))return;
  diagnosticSource='history';
  diagnostic={task:result.task,text:result.analysisPrompt.split('<diagnostic-data>')[1]?.split('</diagnostic-data>')[0]?.trim()??'',analysisPrompt:result.analysisPrompt,truncated:result.truncated,outputUnavailable:false};
  fragment=diagnostic.text;comment='';
 });
}

function createActivityHistoryDetails(item:HistoryItem&{type:'task'|'build'}):HistoryDetails{
 const {id,type}=item,host=historyDetailHost(item);
 const resultTitle=element('h3','','history-result-title');
 const progress=element('p','','history-progress'),error=element('p','','error');
 const output=element('div','','history-output'),footer=element('div','','bootstrap-details-footer');
 const actions=element('div','','bootstrap-history-actions'),technical=element('details','','bootstrap-technical');
 const metadata=element('p','','mono'),editorHost=element('div');
 const cancel=button(t('cancel'),()=>void perform(async()=>{
  if(type==='build')await tool('cancel_build_activity',{activityID:id});
  else await tool('cancel_local_task',{taskID:id});
  await refresh();
 }));
 const analyzeButton=button(t('analyze'),()=>type==='task'?void analyze(id):void analyzeHistoryBuild(id),false,'primary');
 const open=button(t('terminal.open'),()=>{
  if(!detail.terminal){
   detail.terminal=new PrivateTerminal(tool,showError,{waiting:t('bootstrap.terminal.waiting'),unavailable:t('noOutput')});
   output.append(detail.terminal.host);
  }
  const current=type==='task'?state?.tasks.find(task=>task.id===id):state?.builds?.find(build=>build.id===id);
  if(current)detail.terminal.setTaskStatus(current.status);
  void detail.terminal.attach(id).catch(showError);
 });
 const secret=button(t('terminal.secret'),()=>void perform(async()=>{await tool('panel_secret_input',{taskID:id});}));
 const retryCleanup=button(t('bootstrap.retry'),()=>void perform(async()=>{await tool('panel_cleanup_control',{taskID:id,operation:'retry'});await refresh();}));
 actions.append(cancel,retryCleanup,analyzeButton,open,secret);
 technical.append(element('summary',t('task.technical')),metadata);
 footer.append(actions,technical);host.append(resultTitle,progress,error,output,footer,editorHost);
 const detail:HistoryDetails={key:historyKey(item),host,update(current){
  if(current.type==='run')return;
  const activityProgress=current.type==='task'&&current.cleanupPhase==='blocked'?t('cleanup.phase.blocked'):current.type==='build'&&['preparing','running'].includes(current.status)?t(current.phase):current.progress;
  retryCleanup.hidden=current.type!=='task'||current.cleanupPhase!=='blocked';retryCleanup.disabled=busy;
  progress.textContent=activityProgress??'';progress.hidden=!progress.textContent;
  error.textContent=current.type==='build'&&current.errorCode?t('build.error.'+current.errorCode):current.error??'';
  error.hidden=!error.textContent;
  resultTitle.textContent=historyTone(current.status)==='error'?t('history.failure.title')
   :current.type==='build'&&current.status==='succeeded'?t('history.build.success'):'';
  resultTitle.hidden=!resultTitle.textContent;
  cancel.hidden=!current.canCancel;analyzeButton.hidden=!current.diagnosticAvailable;
  open.hidden=current.type==='task'&&current.terminalAvailable===false;
  secret.hidden=current.status!=='running';
  cancel.disabled=analyzeButton.disabled=secret.disabled=busy;
  const parameters=current.type==='build'
   ?[current.parameters.scheme,current.parameters.configuration,current.parameters.destinationID,current.parameters.workspaceTab,
      current.parameters.testPlan,current.parameters.testTarget,...(current.parameters.testIdentifiers??[])]
   :[];
  metadata.textContent=[current.context.checkoutId,current.context.branch,current.context.sha,current.context.xcode,...parameters].filter(Boolean).join('\n');
  if(detail.terminal){
   detail.terminal.setTaskStatus(current.status);
   if(detail.terminal.host.inert)detail.terminal.setVisibility(true);
  }
  if(diagnostic&&diagnosticSource==='history'&&diagnostic.task.id===id){
   const editor=diagnosticEditor();if(editor.parentElement!==editorHost)editorHost.replaceChildren(editor);
  }else if(editorHost.childElementCount)editorHost.replaceChildren();
 }};
 return detail;
}

// MARK: - A persistent, independently leased simulator viewer
const simulatorPanel:SimulatorPanel=new SimulatorPanel(simulatorHost,tool,()=>({context:state?.context??null,simulator:state?.simulator,delivery:state?.delivery,lifecycle:state?.lifecycle,blocked:busy||!!state?.queue?.some(x=>['running','preparing'].includes(x.status)&&!simulatorPanel.ownsManualActivity(x.id))||!!state?.tasks.some(x=>['running','preparing'].includes(x.status))||!!state?.builds?.some(x=>['running','preparing'].includes(x.status))}),refresh,simulatorDeveloperControls,deviceID=>{watchedSimulatorID=deviceID;scheduleWorkspace(true);},()=>buildPanel.simulatorSelectionChanged(),()=>{
 const view=blockNodes.get('simulators');if(view&&!view.summary.hidden)renderSimulatorCompact(view.summary);
});
function updateSimulator(){simulatorPanel.update();}
async function simulatorPrivateRelease(activityID:string){try{await tool('simulator_ui_release_unknown',{activityID});await refresh();}catch(error){showError(error);}}
function availableBlocks():Block[]{return [...catalog.filter(block=>(block!=='simulators'||state?.simulator?.visible===true)&&(block!=='macros'||!!state?.macroPilot)),...(state?.customPanels??[]).map(p=>p.block),...(state?.serviceTools??[]).map(p=>p.block)];}
function renderSimulatorRecovery(){for(const activity of state?.simulator?.activities??[]){if(activity.status!=='unknown'||activity.queueReleased)continue;const row=element('div','','queue-recovery');row.append(element('span','Неизвестный результат команды симулятора · '+activity.id.slice(0,8)));const release=button('Проверить и восстановить очередь',()=>{if(release.dataset.confirm!=='true'){release.dataset.confirm='true';release.textContent='Xcode проверен — освободить очередь';return;}void simulatorPrivateRelease(activity.id);});row.append(release);queueHost.append(row);}}
const fixtureSimulatorActions:Record<string,unknown>[]=[];
const fixtureSimulatorInputEvents:Record<string,unknown>[]=[];
const fixtureContext:Context={checkoutId:'/private/tmp/MimicFixture',branch:'feature/mcp',sha:'fixture-sha',xcode:'/Applications/Xcode.app/Contents/Developer',appleTarget:null,profileID:null,profileRevision:null};
let fixtureBuildDraft:BuildDraft={operation:'build',backend:'cli',scheme:'Fixture',configuration:'Debug',destinationID:'AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA',testPlan:'',testIdentifiers:[],workspaceTab:''};
let fixtureBuildTests:{id:string;target:string;className:string;name:string}[]|null=null;
const fixtureBuildCalls:Record<string,unknown>[]=[];
let fixtureBuildResources:any={blocking:false,status:'ready',platform:'ios',title:'',resourceID:null,expectedVersion:null,canRecover:false,admitting:false};
let fixtureCatalogueProgress:{phase:string;completed:number;total:number;startedAt:string}|null=null;
let fixtureCatalogueFailure=false;
let fixtureCatalogueArgs:Record<string,unknown>={};
const fixtureState:State={delivery:{native:{version:'1.5.0',build:'150'}},codexAppearance:{version:1,revision:0,selection:new URL(location.href).searchParams.get('appearance')??'tileGrid'},appearance:'tileGrid',interface:{version:1,bindings:[{role:'bootstrap',actionID:'prepare',fields:Object.fromEntries(['platform','device','match','full','dependencies','uiDependencies','setup'].map(x=>[x,x]))}]},context:fixtureContext,actions:[{id:'prepare',title:'Подготовка',presentation:'preparation',remote:false,parameters:[...['device','match','full','dependencies','uiDependencies','setup'].map(id=>({id,title:id,kind:'boolean',defaultValue:'true',required:true})),{id:'platform',title:'Платформа',kind:'platform',defaultValue:'ios',required:true}]}],tasks:[{id:'fixture-task',actionID:'prepare',bootstrap:{platform:'ios',phase:'failed',fraction:0},title:t('bootstrap_ios'),status:'failed',createdAt:new Date().toISOString(),context:fixtureContext,diagnosticAvailable:true,canCancel:false}],builds:[{id:'fixture-build',title:t('operation.build'),status:'failed',createdAt:new Date().toISOString(),context:fixtureContext,diagnosticAvailable:true,canCancel:false,tracking:'unavailable',source:'Terminal',phase:'build.phase.failed',parameters:{operation:'build',backend:'cli',scheme:'Fixture',configuration:'Debug',destinationID:'AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA',workspaceTab:''}}],runs:[],jenkinsConfigured:true,progress:t('failed')};
fixtureState.actions.push({id:'cleanup-all',title:'Cleanup',presentation:'regular',remote:false,parameters:[]},{id:'cleanup-derived',title:'DerivedData',presentation:'regular',remote:false,parameters:[]},{id:'test-job',title:'Tests',presentation:'ci',remote:true,parameters:[{id:'ref',title:'Branch',kind:'branch',defaultValue:'',required:true},{id:'plan',title:'Plan',kind:'choice',defaultValue:'SMOKE',choices:['SMOKE','FUNCTIONAL','STATS','FULL'],required:true}]});
fixtureState.interface!.bindings.push({role:'fullCleanup',actionID:'cleanup-all',fields:{}},{role:'derivedDataCleanup',actionID:'cleanup-derived',fields:{}},{role:'uiTests',actionID:'test-job',fields:{branch:'ref',plan:'plan'}});

// Fixture selection is available only in the explicit developer preview.
if(preview){
 const data=new URL(location.href).searchParams.get('data')??'demo';
 if(data==='worst'){
  fixtureContext.branch='feature/infrastructure/dependency-registry-bootstrap-diagnostics';
  fixtureContext.checkoutId='/private/tmp/MimicFixture/MobilePlatformInfrastructureDevelopmentCheckout';
  fixtureState.tasks[0].title='Bootstrap iOS · Mobile Platform Infrastructure';
  fixtureState.builds![0].parameters.scheme='InfrastructureDependencyRegistryConfiguration';
  fixtureState.runs=[{id:'fixture-run',branch:'feature/infrastructure/dependency-registry-bootstrap-diagnostics',plan:'FUNCTIONAL',status:'waiting_for_resource',createdAt:new Date().toISOString(),pipelineID:2811446,jenkinsURL:'https://jenkins.example/job/fixture/1',gitlabURL:'https://gitlab.example/pipelines/2811446',allureURL:'https://allure.example/launch/456',jobs:[{name:'Mobile Platform Infrastructure · UI tests',status:'manual',allowFailure:false,url:'https://gitlab.example/jobs/1'}]}];
 }else if(data==='empty'){fixtureState.tasks=[];fixtureState.builds=[];fixtureState.runs=[];}
 else if(data==='large'){fixtureState.tasks=Array.from({length:1000},(_,index)=>({...fixtureState.tasks[0],id:'fixture-task-'+index}));}
}
let fixtureSimulator:SimulatorState={session:null,activities:[],busy:false,visible:true,version:'27.0',protocolVersion:2};
fixtureState.simulator=fixtureSimulator;
const fixtureSimulatorOptions=new URL(location.href).searchParams;
const fixtureModel=fixtureSimulatorOptions.get('simModel');
const fixtureTablet=fixtureModel==='ipad';
const fixturePhone=fixtureModel==='iphone17pro'?17:18;
let fixtureLandscape=fixtureSimulatorOptions.get('simOrientation')==='landscape';
const fixtureDevice={id:'AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA',name:fixtureTablet?'iPad Fixture':'iPhone Fixture',runtime:'iOS 27',state:'Booted',deviceTypeIdentifier:fixtureTablet?'com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-4th-generation-8GB':`com.apple.CoreSimulator.SimDeviceType.iPhone-${fixturePhone}-Pro`};
if(preview&&fixtureSimulatorOptions.has('simRestoreRun')){
 fixtureBuildDraft.destinationID='';
}
const fixtureDevices=fixtureSimulatorOptions.get('simDevices')==='empty'?[]:fixtureSimulatorOptions.get('simDevices')==='two'?[fixtureDevice,{...fixtureDevice,id:'CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC',name:'Second Device'}]:[{...fixtureDevice,state:fixtureSimulatorOptions.get('simDevices')==='recent'?'Shutdown':'Booted'}];
let fixtureSelectedDeviceID:string|null=fixtureSimulatorOptions.has('simSavedDevice')?fixtureDevices.at(-1)?.id??null:null,fixtureWorkspaceSelected=!fixtureSimulatorOptions.has('simUnauthorized'),fixtureWorkspaceSelecting=false;
const fixtureSimulatorCalls:string[]=[];
if(fixtureSimulatorOptions.has('simProjectless'))fixtureState.context=null;
let fixtureScreenText='Тестовый экран',fixtureCounter=0;
function fixtureFrame():Frame{const canvas=document.createElement('canvas');canvas.width=fixtureLandscape?(fixtureTablet?1194:874):(fixtureTablet?834:402);canvas.height=fixtureLandscape?(fixtureTablet?834:402):(fixtureTablet?1194:874);const context=canvas.getContext('2d')!;context.fillStyle='#f2f2f7';context.fillRect(0,0,canvas.width,canvas.height);context.fillStyle='#202024';context.font='bold 24px system-ui';context.fillText('Mimic · Simulator',24,120);context.font='18px system-ui';context.fillText(fixtureScreenText,24,235);context.fillText('Счётчик: '+fixtureCounter,24,340);return{sessionID:fixtureSimulator.session!.id,revision:fixtureSimulator.session!.revision!,width:canvas.width,height:canvas.height,image:canvas.toDataURL('image/jpeg').split(',')[1],mimeType:'image/jpeg',targets:[{x:24,y:200,width:350,height:60,hitX:200,hitY:230},{x:24,y:300,width:350,height:60,hitX:200,hitY:330}]};}
let fixtureAppearanceFailure=false,fixtureAppearanceDelay=0;
let fixtureCIAnalysisCount=0,fixtureCIAnalysisDelay=0,fixtureCIAnalysisFailure=false;
if(preview&&new URL(location.href).searchParams.get('helper')==='old'){delete fixtureState.codexAppearance;delete fixtureState.appearance;}
async function fixtureTool(name:string,args:Record<string,unknown>):Promise<any>{
 if(name.startsWith('simulator_ui_'))fixtureSimulatorCalls.push(String(args.operation??name));
 if(name==='panel_save_tools_preferences'){if(args.expectedRevision!==toolsPreferences.revision)throw new ToolFailure('Conflict','toolsConflict');const value=validateFavorites({revision:toolsPreferences.revision+1,favorites:args.favorites as ToolID[]});fixtureState.toolsPreferences=value;return value;}
 if(name==='panel_get_tool_configuration')return{missing:fixtureToolsMissing,command:'fixture-tool --project /fixture'};

 if(name==='panel_get_ci_details'){
  const identity=String(args.identity),configured=fixtureCIDetails.get(identity);if(configured){if(configured.delay)await new Promise(resolve=>setTimeout(resolve,configured.delay));return structuredClone(configured.value);}
  const summary=(fixtureState.ciSummaries??[]).find(summary=>ciIdentity(summary)===identity);if(!summary)throw new ToolFailure('Fixture run unavailable','notFound');
  return{summary,loadState:'loaded',jobs:[{id:1,name:'fixture-check',status:summary.status,url:'https://ci.example/jobs/1',allowFailure:false}],bridges:[],sha:'fixture-sha',commitTitle:'Fixture commit',gitlabURL:'https://ci.example/pipelines/'+summary.pipelineID};
 }
 if(name==='panel_get_ci_feed'){
  const runs=fixtureState.ciSummaries??[];
  return{runs:runs.slice(0,Number(args.limit)),hasMore:runs.length>Number(args.limit),loading:!!fixtureState.ciLoading,tracked:[]};
 }


 if(name==='panel_get_workspace')return fixtureWorkspace;
 if(name==='panel_save_workspace'){fixtureWorkspace=args.workspace as any;return{saved:true};}
 if(name==='panel_save_layout'){
  const fixtureParams=new URL(location.href).searchParams;
  const delay=Number(fixtureParams.get('dragSaveDelay')??0);if(delay>0)await new Promise(resolve=>setTimeout(resolve,Math.min(delay,1000)));
  if(fixtureParams.get('dragSaveFailure')==='failed')throw new ToolFailure('Fixture save failed','unavailable');
  if(fixtureParams.get('dragSaveFailure')==='conflict'){fixtureLayout={...fixtureLayout,revision:fixtureLayout.revision+1};fixtureState.layout=fixtureLayout;throw new ToolFailure('Fixture conflict','layoutConflict');}
  const next=args.layout as Layout;if(args.expectedRevision!==fixtureLayout.revision)throw new ToolFailure(t('layout.conflict'),'layoutConflict');fixtureLayout={...validate(next),revision:fixtureLayout.revision+1};fixtureState.layout=fixtureLayout;return fixtureLayout;}
 if(name==='panel_setup'){fixtureLastSetup=String(args.operation);return{done:true};}
 if(name==='panel_branches')return args.origin
  ?{branches:['origin:feature/IOS-21161'],branchChoices:[{id:'origin:feature/IOS-21161',name:'feature/IOS-21161',isRemote:true}]}
  :{branches:['develop','feature/mcp'],branchChoices:[{id:'develop',name:'develop',isRemote:false},{id:'feature/mcp',name:'feature/mcp',isRemote:false}]};
 if(name==='panel_branch_preferences'){fixtureState.branchRebase=!!args.enabled;return{enabled:fixtureState.branchRebase};}
 if(name==='panel_switch_branch'){fixtureContext.branch=String(args.branch);return{done:true};}
 if(name==='panel_build_control'){
  const operation=String(args.operation);
  if(operation==='resources')return structuredClone(fixtureBuildResources);
  if(operation==='restoreResources'){fixtureBuildCalls.push(structuredClone(args));fixtureBuildResources.activity={id:String(args.requestID),status:'queued',phase:t('build.resources.queued'),canCancel:true,startedAt:Date.now(),finishedAt:null,error:null};fixtureBuildResources.canRecover=false;return structuredClone(fixtureBuildResources);}
  if(operation==='get')return{context:fixtureContext,developerDirectory:fixtureContext.xcode,draft:structuredClone(fixtureBuildDraft),catalogue:fixtureBuildTests?{tests:fixtureBuildTests}:null};
  if(operation==='viewed')return{viewed:true};
  if(operation==='checkUnknown'||operation==='releaseUnknown'){const record=fixtureState.builds!.find(record=>record.id===args.activityID) as any;if(!record)throw new ToolFailure(t('build.error.context'),'context');fixtureBuildCalls.push(structuredClone(args));if(operation==='releaseUnknown'){if(!(args.parameters as any)?.confirmed||record.xcodeRecovery?.state!=='unavailable')throw new ToolFailure(t('build.error.context'),'context');record.queueReleased=true;}else if(record.xcodeRecovery?.state==='idle')record.queueReleased=true;return structuredClone(record);}
  if(operation==='save'){fixtureBuildDraft=structuredClone(args.parameters as BuildDraft);return{saved:true};}
  if(operation==='refresh')return{invalidated:true};
  if(operation==='product'){const record=fixtureState.builds!.find(record=>record.id===args.activityID) as any;record.selectedProductID=args.productID;record.stage='installation';record.phase='build.phase.installation';return record;}
  fixtureBuildCalls.push(structuredClone(args));
  const record={id:String(args.requestID),title:operation,status:'queued',createdAt:new Date().toISOString(),context:structuredClone(fixtureContext),diagnosticAvailable:false,canCancel:true,tracking:'live',phase:'build.phase.queued',source:'Codex · вручную',actionKey:'build.action.'+(operation==='catalogue'?'catalogue':operation==='tests'?'testsSelected':operation),parameters:{...(args.parameters as any),operation:operation==='tests'?'test':'build',intent:operation==='run'?'run':operation==='catalogue'?'catalogue':null}};
  fixtureState.builds!.unshift(record);return record;
 }
 if(name==='cancel_local_task'&&fixtureBuildResources.activity?.id===args.taskID){fixtureBuildResources.activity.status='cancelled';fixtureBuildResources.activity.canCancel=false;fixtureBuildResources.activity.finishedAt=Date.now();fixtureBuildResources.canRecover=true;return{};}
 if(name==='cancel_build_activity'){const record=fixtureState.builds!.find(record=>record.id===args.activityID);if(record){record.status='cancelled';record.canCancel=false;(record as any).finishedAt=new Date().toISOString();record.phase='build.phase.cancelled';}return record;}
 if(name==='start_build_configuration'){fixtureCatalogueArgs=args;if(fixtureCatalogueProgress||fixtureCatalogueFailure)return{queryID:'fixture-query',status:'pending',progress:fixtureCatalogueProgress};return{queryID:'fixture-query',status:'ready',result:await fixtureTool('get_build_configuration',args)};}
 if(name==='get_build_configuration_state'){if(fixtureCatalogueFailure)return{status:'failed',message:t('build.error.catalogueProcess')};if(fixtureCatalogueProgress)return{queryID:'fixture-query',status:'pending',progress:fixtureCatalogueProgress};return{status:'ready',result:await fixtureTool('get_build_configuration',fixtureCatalogueArgs)};}
 if(name==='get_build_configuration')return{context:fixtureContext,cli:{schemes:['Fixture','Another'],configurations:['Debug','Release'],destinations:args.scheme?[{id:'AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA',name:'iPhone Fixture'}]:[],testPlans:['Selected'],testTargets:[{name:'FixtureTests',testPlan:'Selected'},{name:'OtherTests',testPlan:'Selected'}]},backends:['cli','xcodeMCP'],xcode:{workspaces:{fixture:'Fixture.xcworkspace'}}};
 if(name==='build_project'||name==='run_selected_tests'){const record={...fixtureState.builds![0],id:String(args.requestID),status:'queued',parameters:{...(args.parameters as any),operation:name==='build_project'?'build':'test'},canCancel:true};fixtureState.builds!.unshift(record);return{activity:record};}
 if(name==='panel_preview_generator'||name==='panel_generate'){const record={actionID:String(args.actionID),toolID:'generation' as ToolID,isPreview:name==='panel_preview_generator',id:String(args.requestID),title:'Fixture generator',status:'succeeded',createdAt:new Date().toISOString(),context:fixtureContext,diagnosticAvailable:false,canCancel:false};fixtureState.tasks.unshift(record);return record;}
 if(name==='panel_get_preview')return{status:'succeeded',plan:{files:[{path:'Sources/Fixture.swift',exists:false}],digest:'a'.repeat(64)}};
 if(name==='panel_secret_input')return{done:true};
 if(name==='panel_terminal_open')return await fixtureTerminalOpen(args);
 if(name==='panel_set_appearance'){if(fixtureAppearanceDelay)await new Promise(resolve=>setTimeout(resolve,fixtureAppearanceDelay));if(fixtureAppearanceFailure)throw new ToolFailure(t('appearance.saveFailed'),'appearanceSave');const old=fixtureState.codexAppearance as AppearanceSnapshot;if(old.revision!==args.expectedRevision)throw new ToolFailure(t('appearance.conflict'),'appearanceConflict');fixtureState.codexAppearance={version:1,selection:args.appearance,revision:old.revision+(old.selection!==args.appearance?1:0)};return{codexAppearance:fixtureState.codexAppearance};}
 if(name==='panel_terminal_poll')return await fixtureTerminalPoll(args);
 if(name==='panel_terminal_send')return await fixtureTerminalSend(args);
 if(name==='panel_terminal_close'){fixtureChannels.delete(String(args.channelID));return{closed:true};}
 if(name==='get_simulator_configuration'||name==='simulator_ui_observe'&&args.operation==='simulator_ui_devices')return{context:fixtureContext,version:fixtureSimulator.version??'27.0',visible:fixtureSimulator.visible,workspaceSelected:fixtureWorkspaceSelected,workspaceAuthorized:false,viewerSelectionVersion:1,workspaceName:fixtureWorkspaceSelected?'DemoApp.xcworkspace':null,workspaceSource:'target',selectedDeviceID:fixtureSelectedDeviceID,authorizationState:fixtureWorkspaceSelecting?'selectingWorkspace':'notRequested',authorizationPending:fixtureWorkspaceSelecting,availability:'requiresNativeAccess',deviceProfiles:{[fixtureDevice.deviceTypeIdentifier]:{model:fixtureTablet?'iPad Pro 11-inch (4th generation)':`iPhone ${fixturePhone} Pro`,width:fixtureTablet?834:402,height:fixtureTablet?1194:874,radii:fixtureTablet?[18,18,18,18]:[62,62,62,62]}},capabilities:{keys:['backspace','return'],directInputReady:false,adaptiveVideo:true},devices:fixtureDevices,recentIDs:[fixtureDevice.id]};
 if(name==='simulator_ui_observe'){
 const operation=args.operation;
 if(operation==='simulator_ui_select_device'){fixtureSelectedDeviceID=String(args.deviceID);return fixtureTool('get_simulator_configuration',{});}
 if(operation==='simulator_ui_authorize'){fixtureWorkspaceSelecting=true;return fixtureTool('get_simulator_configuration',{});}
 if(operation==='simulator_ui_cancel_authorize'){fixtureWorkspaceSelecting=false;return fixtureTool('get_simulator_configuration',{});}
 if(operation==='simulator_ui_attach'){fixtureSimulator.session={id:'BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB',deviceID:String(args.deviceID),context:fixtureContext,revision:1,ready:true};fixtureState.simulator=fixtureSimulator;return{activity:null,state:fixtureSimulator};}
 if(operation==='simulator_ui_input'){
  if(fixtureSimulatorOptions.has('simInputUnavailable'))throw new ToolFailure('Fixture direct input unavailable','unavailable');
  return{sessionID:fixtureSimulator.session?.id,generation:'DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD',width:fixtureFrame().width,height:fixtureFrame().height,orientation:fixtureLandscape?'landscapeLeft':'portrait',revision:fixtureSimulator.session?.revision};
 }
 if(operation==='simulator_ui_input_event'){if(JSON.stringify(Object.keys(args.event as object).sort())!==JSON.stringify(['sessionID','generation','gestureID','sequence','phase','x','y','timestamp'].sort()))throw Object.assign(new Error('arguments'),{code:'arguments'});fixtureSimulatorInputEvents.push(structuredClone(args.event as Record<string,unknown>));const event=args.event as {phase:string;sequence:number};fixtureSimulator.inputOwner=event.phase==='up'||event.phase==='cancel'?null:String(args.viewerID);fixtureSimulator.busy=!!fixtureSimulator.inputOwner;return{accepted:true,sequence:event.sequence};}
 if(operation==='simulator_ui_input_cancel'){fixtureSimulator.inputOwner=null;fixtureSimulator.busy=false;return null;}
 if(operation==='simulator_ui_viewer_heartbeat')return fixtureSimulator;
 if(operation==='simulator_ui_detach'){fixtureSimulator.session=null;return null;}
 if(operation==='simulator_ui_video_stop'||operation==='simulator_ui_video_size')return null;
 if(operation==='simulator_ui_viewer_action')return fixtureTool('simulator_ui_action',args);
 if(operation==='simulator_ui_video')return{mode:'snapshots',reason:'fixture'};
 if(operation==='simulator_ui_frame'&&fixtureFrameError){fixtureFrameError=false;throw new ToolFailure('Fixture session ended','noSession');}
 return fixtureFrame();
 }
 if(name==='get_simulator_activity')return{activity:fixtureSimulator.activities.find(x=>x.id===args.activityID),state:fixtureSimulator};
 if(['start_simulator_session','perform_simulator_action','simulator_ui_action','refresh_simulator_screen','install_simulator_app','close_simulator_session'].includes(name)){
  fixtureSimulatorActions.push(structuredClone(args));const activity:SimulatorActivity={id:String(args.requestID),kind:name,status:'succeeded',queueReleased:false};fixtureSimulator.activities.push(activity);
  if(name==='start_simulator_session')fixtureSimulator.session={id:'BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB',deviceID:String(args.deviceID),context:fixtureContext,revision:1,ready:true};
  else if(name==='close_simulator_session')fixtureSimulator.session=null;
  else if(fixtureSimulator.session){fixtureSimulator.session.revision!++;const action=args.action as {type:string;text?:string};if(action?.type==='text')fixtureScreenText=action.text??'';if(action?.type==='tap')fixtureCounter++;if(action?.type==='orientation')fixtureLandscape=(action as any).orientation.startsWith('landscape');}
  fixtureState.simulator=fixtureSimulator;return activity;
 }
if(name==='panel_run_tool')name='run_local_action';
if(name==='get_action_configuration'){const action=fixtureState.actions.find(x=>x.id===args.actionID)!;return{context:Object.fromEntries(Object.entries(fixtureContext).reverse()),fields:Object.fromEntries(action.parameters.map(p=>[p.id,{defaultValue:p.defaultValue,choices:p.kind==='boolean'?['true','false']:p.kind==='choice'?['yes','no']:p.choices??[]}]))};}if(name==='get_build_diagnostic')return{task:fixtureState.builds![0],analysisPrompt:'Fixture context\n<diagnostic-data>\nFixture: compilation failed\n</diagnostic-data>',truncated:false};if(name==='get_task_diagnostic')return{task:fixtureState.tasks.find(task=>task.id===args.taskID)!,text:'Fixture: dependency unavailable\nExit status: 1',truncated:false,outputUnavailable:false,analysisPrompt:''};if(name==='list_remote_branches'){const configured=fixtureRemoteBranches.get(String(args.query??''));if(configured){if(configured.delay)await new Promise(resolve=>setTimeout(resolve,configured.delay));return{branches:configured.branches};}return{branches:['develop','feature/mcp','feature/very-long-branch-name-for-layout-testing']};}if(name==='run_local_action'){if(args.actionID==='prepare'&&fixtureRejectBootstrap){fixtureRejectBootstrap=false;throw new ToolFailure('Fixture admission refused','context');}if(args.actionID==='prepare')fixtureBootstrapLaunches.push(structuredClone(args));const fixtureAction=fixtureState.actions.find(action=>action.id===args.actionID);const task:LocalTask={toolID:fixtureAction?toolForAction(fixtureAction):undefined,isPreview:false,id:String(args.requestID),actionID:String(args.actionID),...(args.actionID==='prepare'?{bootstrap:{platform:((args.parameters as Record<string,string>)?.platform??'ios') as 'ios'|'tvos',phase:'queued',fraction:0}}:{}),title:t(String(args.actionID)),status:'queued',createdAt:new Date().toISOString(),context:fixtureContext,diagnosticAvailable:false,canCancel:true};fixtureState.tasks.unshift(task);if(task.toolID==='derivedDataCleanup'||task.toolID==='fullCleanup'){fixtureState.cleanup={busyElsewhere:false,active:{id:task.id,toolID:task.toolID,phase:'queued',canCancel:true}};}return task;}if(name==='run_remote_action'){const run:Run={id:String(args.requestID),branch:String(((args.parameters as Record<string,string>)?.ref??fixtureContext.branch)),plan:String((args.parameters as Record<string,string>)?.plan),status:'running',createdAt:new Date().toISOString(),updatedAt:new Date().toISOString(),pipelineID:123,sha:'fixture-sha',jenkinsURL:'https://jenkins.example/job/fixture/1',gitlabURL:'https://gitlab.example/pipelines/123',allureURL:'https://allure.example/launch/456',jobs:[{name:'UI tests',status:'running',allowFailure:false,url:'https://gitlab.example/jobs/1'}]};fixtureState.runs.unshift(run);return run;}if(name==='cancel_local_task'){const task=fixtureState.tasks.find(x=>x.id===args.taskID);if(task){task.status='cancelled';task.canCancel=false;if(task.toolID==='derivedDataCleanup'||task.toolID==='fullCleanup'){fixtureState.cleanup={busyElsewhere:false,result:{id:task.id,toolID:task.toolID,status:'cancelled',finishedAtMS:Date.now()}};}}}return fixtureState;}
let fixtureFrameError=false;
if(preview){(window as any).mimicSimulatorFixture={chooseWorkspace:()=>{fixtureWorkspaceSelected=true;fixtureWorkspaceSelecting=false;},delivery:(value:State['delivery'])=>{fixtureState.delivery=value;accept(fixtureState);render();},failNextFrame:()=>{fixtureFrameError=true;},actions:()=>fixtureSimulatorActions,inputEvents:()=>fixtureSimulatorInputEvents,calls:()=>fixtureSimulatorCalls,agentCommand:()=>{fixtureSimulator.session!.revision!++;accept(fixtureState);render();},setVisible:(visible:boolean)=>{fixtureSimulator.visible=visible;fixtureSimulator.version=visible?'27.0':'26.0';accept(fixtureState);render();},setBusy:(busy:boolean)=>{fixtureSimulator.busy=busy;fixtureSimulator.activities=fixtureSimulator.activities.filter(a=>a.id!=='fixture-foreign-operation');if(busy)fixtureSimulator.activities.push({id:'fixture-foreign-operation',kind:'action',status:'running',queueReleased:false});accept(fixtureState);render();}};}
if(preview){(window as any).mimicCIFixture={analysis:(delay=0,fail=false)=>{fixtureCIAnalysisDelay=delay;fixtureCIAnalysisFailure=fail;},analysisCount:()=>fixtureCIAnalysisCount,sent:()=>fixtureSentMessage,configured:(value:boolean)=>{fixtureState.ciConfigured=value;state=fixtureState;render();},lastSetup:()=>fixtureLastSetup,set:(summary:CICompactSummary|null)=>{fixtureState.ciSummary=summary;fixtureState.ciSummaries=summary?[summary]:[];state=fixtureState;render();},setRuns:(summaries:CICompactSummary[])=>{fixtureState.ciSummary=summaries[0];fixtureState.ciSummaries=summaries;state=fixtureState;render();},details:(identity:string,value:CIInspection,delay=0)=>fixtureCIDetails.set(identity,{value,delay}),branches:(query:string,branches:string[],delay=0)=>fixtureRemoteBranches.set(query,{branches,delay}),mode:(mode:'mini'|'full'|'expanded')=>{savedLayout=standard();if(mode==='full')resize(savedLayout,'ci','full');fixtureState.layout=savedLayout;expanded=mode==='expanded'?'ci':null;render();},current:()=>fixtureState.ciSummary};}
let fixtureLastSetup='';
const fixtureCIDetails=new Map<string,{value:CIInspection;delay:number}>();
const fixtureRemoteBranches=new Map<string,{branches:string[];delay:number}>();
let fixtureToolsMissing:string[]=[];
if(preview)(window as any).mimicToolsFixture={
 labels:(labels:Pick<UIInterface,'toolTitles'|'generatorTitles'|'toolDescriptions'|'toolEffects'|'generatorDescriptions'>)=>{Object.assign(fixtureState.interface!,{toolTitles:undefined,generatorTitles:undefined,toolDescriptions:undefined,toolEffects:undefined,generatorDescriptions:undefined},labels);accept(fixtureState);render();},
 mode:(mode:'mini'|'full'|'expanded')=>{savedLayout=standard();if(mode==='full')resize(savedLayout,'utils','full');fixtureState.layout=savedLayout;expanded=mode==='expanded'?'utils':null;selectedTool=null;render();},
 tasks:(tasks:LocalTask[])=>{fixtureState.tasks=tasks;accept(fixtureState);render();},
 appearance:(value:unknown)=>{fixtureState.appearance=value;fixtureState.codexAppearance=typeof value==='string'&&['tileGrid','windows95','windowsXP'].includes(value)?{version:1,selection:value,revision:Math.max((fixtureState.codexAppearance as AppearanceSnapshot)?.revision??0,appearanceState.snapshot?.revision??0)+1}:undefined;accept(fixtureState);render();},
 appearanceSave:(failure:boolean,delay=0)=>{fixtureAppearanceFailure=failure;fixtureAppearanceDelay=delay;},
 favorites:(favorites:ToolID[])=>{toolsPreferences=validateFavorites({revision:toolsPreferences.revision+1,favorites});fixtureState.toolsPreferences=toolsPreferences;render();},
 unavailable:(missing:string[])=>{fixtureToolsMissing=missing;toolConfigurations.clear();render();},
 current:()=>({compactTool:toolsPopup.matches(':popover-open')?toolsPopupTool:undefined,expanded,selectedTool,toolGenerator,favorites:toolsPreferences.favorites,selection,layoutDraft:editLayout,dragPhase:cardDrag.session?.gesture.phase??null,drafts:Object.fromEntries(actionValues)}),
 context:()=>fixtureContext,
};
/** Preview-only state changes exercise header admission and status without a live checkout. */
if(preview)(window as any).mimicBuildFixture={
 recovery:(state='unavailable',long=false)=>{const record:any={id:crypto.randomUUID(),parameters:{...fixtureBuildDraft,backend:'xcodeMCP',intent:'run'},context:structuredClone(fixtureContext),title:'Собрать и запустить',source:'Codex',createdAt:new Date().toISOString(),startedAt:new Date(Date.now()-27000).toISOString(),finishedAt:new Date().toISOString(),status:'unknown',stage:'compilation',phase:'build.phase.unknown',actionKey:'build.action.run',canCancel:false,errorCode:'runUnconfirmed',queueReleased:state==='idle',runDiagnostic:{category:'launch',step:'mcp.runProject',message:long?'Failed to track run action. '+('ОченьДлиннаяСтрока🙂').repeat(24):'Failed to track run action. The run was not confirmed.'},xcodeRecovery:{state,message:state==='unavailable'?'Нет доступа к состоянию выбранного Xcode.':''}};fixtureState.builds=[record];accept(fixtureState);render();},
 resources:async(status:string,activityStatus?:string)=>{fixtureBuildResources={blocking:status!=='ready',status,title:'Nebula',platform:'ios',resourceID:'fixture-resources',expectedVersion:'26.10.03',canRecover:['missing','stale'].includes(status),admitting:false};if(activityStatus)fixtureBuildResources.activity={id:'fixture-recovery',status:activityStatus,phase:t('build.resources.restoring'),canCancel:['queued','running'].includes(activityStatus),startedAt:Date.now()-18000,finishedAt:null,error:activityStatus==='failed'?t('build.resources.verificationFailed'):null};await (buildPanel as any).loadResources(true);render();},
 catalogueProgress:(phase:string|null,completed=0,total=3)=>{fixtureCatalogueProgress=phase?{phase,completed,total,startedAt:fixtureCatalogueProgress?.startedAt??new Date(Date.now()-38000).toISOString()}:null;},
 catalogueFailure:(failed:boolean)=>{fixtureCatalogueFailure=failed;},
 workflow:(worst=false,finished=false)=>{
  fixtureContext.sha='3c58385c4fcc824bf5c4867d7a594853870a9746';
  const record:any={id:crypto.randomUUID(),parameters:{...fixtureBuildDraft,intent:null,operation:'test',scheme:worst?'InfrastructureDependencyRegistryConfigurationSelectedTests':'DemoApp',testCount:worst?10000:332},context:{...structuredClone(fixtureContext),sha:'3c58385c4fcc824bf5c4867d7a594853870a9746'},source:worst?'Claude Code':'Codex',createdAt:new Date().toISOString(),startedAt:new Date(Date.now()-63000).toISOString(),finishedAt:finished?new Date().toISOString():null,actionKey:'build.action.testsSelected',status:finished?'succeeded':'running',stage:'verifyingCoverage',phase:finished?'build.phase.succeeded':'build.phase.verifyingCoverage',canCancel:!finished,selectedTestCount:worst?10000:332,workflowPendingCount:3,progressFraction:finished?1:null};
  if(finished)record.verificationSummary={verdict:'passed',methodCount:record.selectedTestCount,caseCount:record.selectedTestCount*4,caseCoverage:'unknown'};
  fixtureState.builds=[record];accept(fixtureState);render();
 },
 calls:()=>fixtureBuildCalls,
 mode:(mode:'mini'|'full'|'extended')=>{savedLayout=standard();savedLayout.rows=[{id:'build-fixture',slots:mode==='mini'?['builds','cleanup']:['builds']},...(mode==='mini'?[]:[{id:'build-neighbour',slots:['cleanup',null] as (Block|null)[]}]),{id:'build-bootstrap-neighbour',slots:['bootstrap']}];fixtureState.layout=savedLayout;expanded=mode==='extended'?'builds':null;render();},
 empty:()=>{fixtureState.builds=[];render();},
 task:(status:string,stage='compilation',count:number|null=null)=>{let record=fixtureState.builds![0] as any;if(!record){record={id:crypto.randomUUID(),parameters:{...fixtureBuildDraft,intent:'run'},context:structuredClone(fixtureContext),source:'Codex',createdAt:new Date().toISOString(),actionKey:'build.action.run'};fixtureState.builds!.unshift(record);}record.status=status;record.stage=stage;record.canCancel=['queued','preparing','running'].includes(status);record.startedAt??=new Date(Date.now()-63000).toISOString();record.finishedAt=record.canCancel?null:new Date().toISOString();record.phase='build.phase.'+(status==='running'?stage==='compilation'?'running':stage:status);record.completedStages=count;record.progressTotal=3;record.progressFraction=status==='succeeded'?1:count==null?null:count/3;if(record.parameters.intent==='catalogue'&&status==='succeeded')fixtureBuildTests=['testOne()','testTwo()','testAnother()'].map((name,index)=>({id:'FixtureTests/'+(index===2?'Other':'Checkout')+'/'+name,target:'FixtureTests',className:index===2?'Other':'Checkout',name}));render();},
 products:()=>{const record=fixtureState.builds![0] as any;record.stage='products';record.phase='build.phase.products';record.status='running';record.products=[1,2].map(i=>({path:'/fixture/App'+i+'.app',name:'App'+i,bundleIdentifier:'fixture.app'+i}));render();},
 changeContext:()=>{fixtureContext.sha+='-next';accept(fixtureState);render();},
 draft:()=>fixtureBuildDraft,
};
if(preview)(window as any).mimicChromeFixture={update:(patch:Partial<State>)=>{Object.assign(fixtureState,patch);accept(fixtureState);render();}};
// MARK: - Quiet status notifications
// MARK: - Disposable preview contracts; never connected to a real executor
let fixtureLayout=standard();
if(preview&&new URL(location.href).searchParams.get('layout')==='empty')fixtureLayout.rows=[];
if(preview&&new URL(location.href).searchParams.get('layout')==='one')fixtureLayout.rows=fixtureLayout.rows.slice(0,1);
if(preview&&new URL(location.href).searchParams.get('layout')==='all')fixtureLayout.rows=catalog.map(block=>({id:crypto.randomUUID(),slots:block==='cleanup'?[block,null]:[block]}));
let fixtureWorkspace:NonNullable<State['workspace']>={drafts:{}};
if(preview&&fixtureSimulatorOptions.has('simRestoreRun'))fixtureWorkspace={expanded:'simulators',simulatorView:{deviceID:fixtureDevice.id,compact:false},drafts:{}};
fixtureState.layout=fixtureLayout;fixtureState.workspace=fixtureWorkspace;
for(const role of ['generateUI','generateModule','generateFeature','localization','protocols','format','fullCleanup','derivedDataCleanup','qualityGates','beta']){
 const remote=['qualityGates','beta'].includes(role),generator=role.startsWith('generate');
 const parameters:Action['parameters']=generator?[{id:'name',title:t('generator.name'),kind:'text',defaultValue:'Fixture',required:true}]:role==='qualityGates'?[{id:'branch',title:t('branch'),kind:'branch',defaultValue:'develop',required:true},...['swiftLint','unusedCode','tests'].map(id=>({id,title:id,kind:'boolean',defaultValue:'true',required:true}))]:role==='beta'?[{id:'branch',title:t('branch'),kind:'branch',defaultValue:'develop',required:true},...['target','rebase','upload'].map(id=>({id,title:id,kind:'choice',defaultValue:'yes',choices:[],required:true}))]:[];
 fixtureState.actions.push({id:role,title:blockTitle(role as Block),presentation:generator?'generator':remote?'ci':'regular',remote,parameters});fixtureState.interface!.bindings.push({role,actionID:role,fields:Object.fromEntries(parameters.map(p=>[p.id,p.id]))});
}
const fixtureBootstrapLaunches:Record<string,unknown>[]=[],fixtureTranscripts=new Map<string,string>();let fixtureRejectBootstrap=false;
let fixtureSentMessage='',fixtureInputCount=0;
/** Preview-only control of the data boundary, shared by layout/terminal acceptance fixtures. */
if(preview)(window as any).mimicBootstrapFixture={
 launches:fixtureBootstrapLaunches,
 mode(mode:'mini'|'full'|'expanded'){
  savedLayout=standard();if(mode==='mini')resize(savedLayout,'bootstrap','mini');fixtureState.layout=structuredClone(savedLayout);expanded=mode==='expanded'?'bootstrap':null;
  render();
 },
 task(status:string,platform:'ios'|'tvos'='ios',reuse=false,error='',retainHistory=false){
  const previous=fixtureState.tasks.find(task=>task.bootstrap),id=reuse&&previous?previous.id:crypto.randomUUID();
  const task:LocalTask={id,actionID:'prepare',title:t('bootstrap_'+platform),bootstrap:{platform,phase:status,fraction:status==='succeeded'?1:.4,resolvedSteps:status==='succeeded'?10:4,totalSteps:10,canRepeat:!['queued','running','blocked'].includes(status),stages:['dependencies','uiTests','setup'],currentStage:status==='running'?'uiTests':null,completedStages:status==='succeeded'?['dependencies','uiTests','setup']:status==='running'?['dependencies']:[]},status,context:fixtureContext,createdAt:new Date().toISOString(),startedAt:new Date(Date.now()-41000).toISOString(),finishedAt:['queued','running','blocked'].includes(status)?null:new Date().toISOString(),canCancel:['queued','running','blocked'].includes(status),diagnosticAvailable:['failed','interrupted'].includes(status),error};
  if(status==='blocked'){task.status='queued';task.bootstrap!.phase='blocked';}
  fixtureState.tasks=fixtureState.tasks.filter(task=>task.id!==id&&(retainHistory||!task.bootstrap));fixtureState.tasks.unshift(task);
  if(!fixtureTranscripts.has(id))fixtureTranscripts.set(id,'Mimic fixture terminal\r\n');accept(fixtureState);render();return id;
 },
 output(taskID:string,text:string){fixtureTranscripts.set(taskID,(fixtureTranscripts.get(taskID)??'')+text);},
 unavailable(taskID:string){fixtureTranscripts.set(taskID,'');},
 refreshContext(){fixtureState.context={...fixtureContext,sha:'updated-fixture-sha'};accept(fixtureState);render();},
 rejectNext(){fixtureRejectBootstrap=true;},
 empty(){fixtureState.tasks=fixtureState.tasks.filter(task=>!task.bootstrap);accept(fixtureState);render();},
 disconnected(value:boolean){stale=value;render();},
 missingContext(value:boolean){fixtureState.context=value?null:fixtureContext;accept(fixtureState);render();},
 get sent(){return fixtureSentMessage;},get inputCount(){return fixtureInputCount;},
};
const fixtureChannels=new Map<string,{id:string;taskID:string;threadID:string;key:CryptoKey;sent:number;received:number;last:string}>();
const fixtureBytes=(value:string)=>Uint8Array.from(atob(value),c=>c.charCodeAt(0)),fixture64=(value:Uint8Array)=>btoa(Array.from(value,b=>String.fromCharCode(b)).join(''));
async function fixtureTerminalOpen(args:Record<string,unknown>){const pair=await crypto.subtle.generateKey({name:'ECDH',namedCurve:'P-256'},false,['deriveBits']),peer=await crypto.subtle.importKey('raw',fixtureBytes(String(args.publicKey)),{name:'ECDH',namedCurve:'P-256'},false,[]),secret=await crypto.subtle.deriveBits({name:'ECDH',public:peer},pair.privateKey,256),material=await crypto.subtle.importKey('raw',secret,'HKDF',false,['deriveKey']),id=crypto.randomUUID().toUpperCase(),taskID=String(args.taskID),threadID='fixture-thread',key=await crypto.subtle.deriveKey({name:'HKDF',hash:'SHA-256',salt:new TextEncoder().encode(id),info:new TextEncoder().encode('mimic-panel-terminal-v1')},material,{name:'AES-GCM',length:256},false,['encrypt','decrypt']);fixtureChannels.set(id,{id,taskID,threadID,key,sent:0,received:0,last:''});return{channelID:id,taskID,threadID,publicKey:fixture64(new Uint8Array(await crypto.subtle.exportKey('raw',pair.publicKey)))};}
async function fixtureTerminalPoll(args:Record<string,unknown>){
 const c=fixtureChannels.get(String(args.channelID))!,task=fixtureState.tasks.find(task=>task.id===c.taskID),snapshot=fixtureTranscripts.get(c.taskID)??'Mimic fixture terminal\r\n',reset=!snapshot.startsWith(c.last),output=reset?snapshot:snapshot.slice(c.last.length);c.last=snapshot;
 const sequence=++c.sent,iv=crypto.getRandomValues(new Uint8Array(12)),aad=new TextEncoder().encode(`${c.id}|${c.taskID}|${c.threadID}|output|${sequence}`),plaintext=new TextEncoder().encode(stableJSON({bytes:fixture64(new TextEncoder().encode(output)),reset,canInput:task?.status==='running',outputAvailable:!!snapshot,finished:!!task&&!['queued','running'].includes(task.status)})),encrypted=new Uint8Array(await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:aad},c.key,plaintext)),combined=new Uint8Array(12+encrypted.length);combined.set(iv);combined.set(encrypted,12);return{sequence,data:fixture64(combined)};
}
async function fixtureTerminalSend(args:Record<string,unknown>){const c=fixtureChannels.get(String(args.channelID))!,packet=args.packet as {sequence:number;data:string};if(packet.sequence!==c.received+1)throw new Error('sequence');const data=fixtureBytes(packet.data);const plaintext=await crypto.subtle.decrypt({name:'AES-GCM',iv:data.slice(0,12),additionalData:new TextEncoder().encode(`${c.id}|${c.taskID}|${c.threadID}|input|${packet.sequence}`)},c.key,data.slice(12));if(JSON.parse(new TextDecoder().decode(plaintext)).input)fixtureInputCount++;c.received=packet.sequence;return{accepted:true};}


app.onteardown=async()=>{clearInterval(uiClock);clearTimeout(statePollTimer);cardDrag.cancel();await disposeHistoryDetails();await disposeBootstrapHistory();await bootstrapTerminal?.dispose();await simulatorPanel.dispose();return {};};
app.ontoolresult=params=>{if(params.structuredContent){accept({...params.structuredContent,...(params._meta?.['mimic/workspace'] as object??{})} as State);render();}};
function hostStyle(context:ReturnType<App['getHostContext']>){if(context?.theme)applyDocumentTheme(context.theme);if(context?.styles?.variables)applyHostStyleVariables(context.styles.variables);updateBootstrap();}
for(const query of ['(prefers-color-scheme: dark)','(prefers-contrast: more)'])matchMedia(query).addEventListener('change',()=>updateBootstrap());
app.onhostcontextchanged=context=>hostStyle(context);
render();
if(preview){accept(fixtureState);const options=new URL(location.href).searchParams,recovery=options.get('recovery'),mode=options.get('buildMode');if(recovery&&['unavailable','busy','idle'].includes(recovery)){if(mode==='mini'||mode==='full')(window as any).mimicBuildFixture.mode(mode);(window as any).mimicBuildFixture.recovery(recovery,options.get('long')==='1');}if(options.get('uiTheme')==='dark')document.documentElement.dataset.theme='dark';render();}else if(openCode){
 setPanelHostVisible(false);
 void refresh();
}else{void app.connect().then(()=>{hostStyle(app.getHostContext());simulatorHost.dataset.hostConnectDomains=JSON.stringify(app.getHostCapabilities()?.sandbox?.csp?.connectDomains??[]);return refresh();}).catch(()=>showError(new Error(t('connecting'))));}
let statePollTimer:ReturnType<typeof setTimeout>|undefined,uiClock:ReturnType<typeof setInterval>|undefined;
function scheduleStatePoll(delay?:number){
 clearTimeout(statePollTimer);if(panelIsHidden()||preview)return;
 const active=[...(state?.tasks??[]),...(state?.builds??[])].some(task=>['queued','preparing','running','unknown'].includes(task.status));
 const ciWorking=state?.ciRepairs?.some(repair=>repair.sending||repair.canStop&&!repair.canResume);
 const macroWorking=macroPreviewPanel.isWorking||pilotMacroPanel.isWorking;
 statePollTimer=setTimeout(()=>{if(!busy)void refresh(false,true);else scheduleStatePoll();},delay??(macroWorking||ciWorking?1000:active?5000:30000));
}
function syncVisibleClocks(){clearInterval(uiClock);clearTimeout(statePollTimer);if(panelIsHidden()){cleanupCard.hide();return;}uiClock=setInterval(()=>{tickCI();tickBootstrap();const simulator=blockNodes.get('simulators');if(simulator&&!simulator.summary.hidden)renderSimulatorCompact(simulator.summary);},1000);scheduleStatePoll();}
// Revisions skip unchanged payloads; hidden panels have no background UI timers.
syncVisibleClocks();
document.addEventListener('visibilitychange',()=>{syncVisibleClocks();if(!panelIsHidden()&&!preview)void refresh(false,true);});
openCode?.onVisibility(setPanelHostVisible);

// Disposable acceptance fixtures only; live panels never expose their drag transaction.
if(preview)(window as any).mimicDragFixture={
 set:(layout:Layout)=>{cardDrag.cancel();savedLayout=validate(structuredClone(layout));fixtureLayout=savedLayout;fixtureState.layout=savedLayout;state=fixtureState;editLayout=null;expanded=null;render();},
 snapshot:()=>({saved:structuredClone(savedLayout),shown:structuredClone(cardDrag.layout??savedLayout),valid:cardDrag.session?.preview.valid??false,point:cardDrag.session?{x:cardDrag.session.x,y:cardDrag.session.y}:null,target:cardDrag.session?.preview.target})
};

if(preview)(window as any).mimicCleanupFixture={
 update:(cleanup:CleanupState)=>{fixtureState.cleanup=cleanup;accept(fixtureState);render();},
 tasks:()=>fixtureState.tasks.filter(task=>task.toolID==='derivedDataCleanup'||task.toolID==='fullCleanup')
};
