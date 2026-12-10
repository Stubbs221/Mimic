import {classifiedElement as node,setTooltip} from './ui-kit';
import {fadePopup,RetroScrollbar} from './retro-interactions';
import {MimicAbout,type MimicDelivery} from './about';
import type {BranchOperation} from './branch-switch';
// Created by Василий Маслов on 08.10.2026.
type Context={checkoutId:string;branch:string;sha:string;xcode:string;profileID:string|null;profileRevision:string|null};
type Activity={type:'task'|'build'|'run';id:string;title:string;status:string;needsInput?:boolean};
type SetupOperation='profile'|'xcode'|'target'|'credentials'|'notifications'|'appearance';
const setupOperations:readonly SetupOperation[]=['profile','xcode','target','credentials','notifications','appearance'];
type Presentation={profileImport?:{importing:boolean;failed:boolean};setupPending?:boolean;setupError?:string;retro?:boolean;delivery?:MimicDelivery;context:Context|null;busy:boolean;locked:boolean;stale:boolean;editing:boolean;rebase:boolean;branchOperation?:BranchOperation|null;catalogOpen:boolean;historyOpen:boolean;activity:Activity|null;progress?:string;needsBinding?:boolean};
type Dependencies={t:(key:string)=>string;preference:HTMLElement;branches:()=>void;retryBranches:()=>void;switchBranch:(branch:string)=>void;cancelBranch:()=>void;refresh:()=>void;newAction:()=>void;history:()=>void;edit:(focusToolbar?:boolean)=>void;setup:(operation:SetupOperation)=>void;bind:()=>void;select:(activity:Activity)=>void};
export type BranchChoice={id:string;name:string;isRemote:boolean};
type Popup='branches'|'context'|'settings'|'menu'|'appearance';

function icon(name:string){const n=node('span','chrome-icon chrome-icon-'+name);n.setAttribute('aria-hidden','true');return n;}

/** C1 owns presentation only. Existing panel handlers retain task, checkout and request identities. */
export class PanelChrome {
 readonly host=node('section','panel-chrome');
 private readonly identity=node('button','chrome-project');
 private readonly project=node('span','chrome-project-name');
 private readonly branch=node('button','chrome-branch');
 private readonly branchName=node('span','chrome-branch-name');
 private readonly rebase=node('span','chrome-rebase','R');
 private readonly rebaseControl=node('div','chrome-rebase-control');
 private readonly layoutButton:HTMLButtonElement;
 private readonly rebaseButton:HTMLButtonElement;
 private readonly heading=node('h1','chrome-identity');
 private readonly row=node('div','chrome-row');
 private readonly projectRow=node('div','chrome-project-row');
 private readonly actions=node('div','chrome-actions');
 private readonly status=node('button','chrome-status');
 private readonly popup=node('section','chrome-popover');
 private readonly popupBody=node('div','chrome-popover-body');
 private readonly popupTitle=node('h2');
 private readonly search=node('input','chrome-branch-search');
 private readonly select=node('select');
 private readonly branchOptions=node('div','chrome-branch-options');
 private readonly currentBranch=node('p','chrome-current-branch');
 private readonly branchMessage=node('p','chrome-branch-message');
 private readonly branchRetry:HTMLButtonElement;
 private readonly branchCancel:HTMLButtonElement;
 private readonly rebaseHelp=node('p','chrome-branch-rebase-help');
 private readonly switchButton:HTMLButtonElement;
 private readonly branchBody=node('div','chrome-branch-picker');
 private readonly branchViewport=node('div','chrome-branch-viewport retro-native-scroll');
 private readonly branchFrame=node('div','chrome-branch-frame retro-scroll-container');
 private readonly branchRail=new RetroScrollbar(this.branchViewport);
 private readonly actionButton:HTMLButtonElement;
 private readonly historyButton:HTMLButtonElement;
 private readonly settingsButton:HTMLButtonElement;
 private readonly menuButton:HTMLButtonElement;
 private readonly about:MimicAbout;
 private readonly setupButtons=new Map<SetupOperation,HTMLButtonElement>();
 private readonly setupMessage=node('p','chrome-setup-message');
 private setupTrigger:HTMLButtonElement|null=null;
 private state:Presentation|null=null;
 private opened:Popup|null=null;
 private trigger:HTMLButtonElement|null=null;
 private branchChoices:BranchChoice[]=[];
 private branchRevision=0;
 private branchLoading=false;
 private originLoading=false;
 private branchError='';
 private branchRequestError='';
 private contextSignature='';
 private branchContext='';
 private editFromMenu=false;

 constructor(private readonly dependencies:Dependencies){
  const {t}=dependencies;
  this.about=new MimicAbout(t);
  this.setupMessage.setAttribute('role','status');
  this.setupMessage.hidden=true;
  for(const operation of setupOperations){
   const control=this.textButton(t('setup.'+operation),()=>{
    this.setupTrigger=control;
    dependencies.setup(operation);
   });
   control.dataset.setup=operation;
   control.className='quiet';
   this.setupButtons.set(operation,control);
  }
  const heading=this.heading,row=this.row;
  this.identity.type='button';this.identity.append(node('span','chrome-brand',t('title')),this.project);heading.append(this.identity);
  this.identity.onclick=()=>this.toggle('context',this.identity);
  this.identity.setAttribute('aria-label',t('context.details'));setTooltip(this.identity, t('context.details'));
  this.branch.type='button';this.branch.append(icon('branch'),this.branchName,icon('chevron'),this.rebase);
  this.branch.setAttribute('aria-label',t('branch.local'));this.branch.onclick=dependencies.branches;
  setTooltip(this.rebase, t('branch.rebase'));this.rebase.setAttribute('aria-label',t('branch.rebase'));
  this.actionButton=this.iconButton('plus',t('newAction'),()=>{this.close(false);dependencies.newAction();});
  this.historyButton=this.iconButton('history',t('history'),()=>{this.close(false);dependencies.history();});
  this.settingsButton=this.iconButton('gear',t('settings'),()=>this.toggle('settings',this.settingsButton));
  this.menuButton=this.iconButton(null,t('chrome.menu'),()=>this.toggle('menu',this.menuButton));
  this.menuButton.textContent='⋯';this.menuButton.classList.add('chrome-more');
  this.rebaseButton=this.textButton('Rebase',()=>dependencies.preference.querySelector<HTMLInputElement>('input')?.click());this.rebaseButton.className='chrome-rebase-button';
  this.layoutButton=this.textButton(t('layout.edit'),dependencies.edit);this.layoutButton.className='chrome-layout';
  this.actions.append(this.actionButton,this.historyButton,this.settingsButton,this.menuButton);
  row.append(heading,this.branch,this.actions);
  this.status.type='button';this.status.onclick=()=>{if(this.state?.activity)dependencies.select(this.state.activity);};
  const live=node('div','chrome-status-region');live.setAttribute('role','status');live.append(this.status);
  this.popup.id='mimic-chrome-popover';this.popup.hidden=true;this.popup.setAttribute('role','region');
  const popupHeader=node('div','chrome-popover-heading'),close=this.textButton(t('chrome.close'),()=>this.close());
  close.classList.add('chrome-close','retro-close-control');close.dataset.caption='close';close.textContent='×';close.setAttribute('aria-label',t('chrome.close'));
  popupHeader.append(this.popupTitle,close);this.popup.append(popupHeader,this.popupBody,this.setupMessage);
  for(const button of [this.identity,this.branch,this.settingsButton,this.menuButton]){button.setAttribute('aria-controls',this.popup.id);button.setAttribute('aria-expanded','false');}
  this.popup.addEventListener('keydown',event=>{if(event.isComposing||!['ArrowDown','ArrowUp','Home','End'].includes(event.key)||this.opened==='appearance'||!(event.target instanceof HTMLButtonElement))return;const container=this.opened==='branches'?this.branchOptions:this.popupBody;const options=Array.from(container.querySelectorAll<HTMLButtonElement>('button:not(:disabled)')),index=options.indexOf(event.target);if(index<0)return;event.preventDefault();const next=event.key==='Home'?0:event.key==='End'?options.length-1:(index+(event.key==='ArrowDown'?1:-1)+options.length)%options.length;options[next]?.focus();});
  this.host.append(row,this.projectRow,live,this.popup);this.host.hidden=true;
  this.search.type='search';this.search.placeholder=t('branch.picker.search');this.search.setAttribute('aria-label',t('branch.picker.search'));
  this.search.oninput=()=>this.renderBranches();this.select.setAttribute('aria-label',t('branch.local'));
  this.select.onchange=()=>this.updateSwitch();
  this.switchButton=this.textButton(t('branch.switch'),()=>dependencies.switchBranch(this.select.value));
  this.switchButton.className='primary';this.switchButton.dataset.action='branch-switch';
  this.branchRetry=this.textButton(t('branch.picker.retry'),dependencies.retryBranches);this.branchRetry.hidden=true;
  this.branchCancel=this.textButton(t('branch.picker.cancel'),dependencies.cancelBranch);this.branchCancel.hidden=true;
  this.branchMessage.setAttribute('role','status');
  this.rebaseHelp.textContent=t('branch.rebase.help');this.rebaseHelp.id='mimic-branch-rebase-help';
  this.select.hidden=true;this.branchOptions.setAttribute('role','listbox');this.branchOptions.setAttribute('aria-label',t('branch.choose'));
  this.branchBody.append(this.search,this.currentBranch,this.select,this.branchOptions,this.branchMessage,this.branchRetry,this.branchCancel,this.rebaseHelp,this.switchButton);
  this.branchViewport.append(this.branchBody);
  this.branchFrame.append(this.branchViewport,this.branchRail.rail);
  this.search.addEventListener('keydown',event=>{if(event.key==='ArrowDown'&&!event.isComposing){const option=this.branchOptions.querySelector<HTMLButtonElement>('button:not(:disabled)');if(option){event.preventDefault();option.focus();}}});
  window.addEventListener('resize',()=>this.fitPopup(),{passive:true});
  window.addEventListener('scroll',()=>this.fitPopup(),{passive:true});
  new ResizeObserver(()=>this.fitPopup()).observe(this.row);
  // Capture Escape before the grid's window handler, preserving an active layout draft.
  window.addEventListener('keydown',event=>{if(event.key==='Escape'&&!event.isComposing&&this.opened){event.preventDefault();event.stopImmediatePropagation();this.close();}},true);
  document.addEventListener('pointerdown',event=>{if(this.opened&&event.target instanceof Node&&!this.host.contains(event.target))this.close(false);});
 }

 update(state:Presentation){
  const previous=this.state;this.state=state;this.host.hidden=false;
  this.about.update(state.delivery);
  if(!!previous?.retro!==!!state.retro){
   const focused=document.activeElement as HTMLElement;
   if(state.retro){this.projectRow.append(this.branch,this.rebaseControl,this.settingsButton);if(this.opened!=='branches')this.rebaseControl.append(this.dependencies.preference);this.rebaseControl.append(this.rebaseButton);this.actions.replaceChildren(this.actionButton,this.historyButton,this.layoutButton,this.menuButton);}
   else{this.row.insertBefore(this.branch,this.actions);this.actions.replaceChildren(this.actionButton,this.historyButton,this.settingsButton,this.menuButton);}
   if(focused?.isConnected)focused.focus({preventScroll:true});
  }
  this.settingsButton.textContent=state.retro?this.dependencies.t('settings'):'';
  if(!state.retro&&!this.settingsButton.firstChild)this.settingsButton.append(icon('gear'));
  this.rebaseButton.disabled=!!this.dependencies.preference.querySelector<HTMLInputElement>('input')?.disabled;this.rebaseButton.setAttribute('aria-pressed',String(!!this.dependencies.preference.querySelector<HTMLInputElement>('input')?.checked));
  this.layoutButton.textContent=state.retro?this.dependencies.t('appearance.grid'):this.dependencies.t('layout.edit');
  this.actionButton.setAttribute('data-label',this.dependencies.t('appearance.newAction'));this.historyButton.setAttribute('data-label',this.dependencies.t('history'));
  this.layoutButton.disabled=state.editing;
  this.host.hidden=false;
  const branchContext=JSON.stringify([state.context?.checkoutId,state.context?.branch,state.context?.sha]);
  if(previous&&branchContext!==this.branchContext){
   const hadBranchPicker=this.opened==='branches';
   if(this.opened==='branches')this.close(false);
   this.branchChoices=[];this.search.value='';this.select.value='';
   if(hadBranchPicker&&!state.locked)requestAnimationFrame(()=>{if(!this.opened&&!this.branch.disabled)this.branch.focus({preventScroll:true});});
  }
  this.branchContext=branchContext;
  if(state.editing&&!previous?.editing)this.close(false);
  if(this.opened==='branches'&&state.branchOperation?.phase==='awaitingWorktreeRelease'&&
     (previous?.branchOperation?.id!==state.branchOperation.id||previous?.branchOperation?.phase!==state.branchOperation.phase))this.close(false);
  const project=state.context?.checkoutId.split('/').filter(Boolean).at(-1)??this.dependencies.t('noCheckout');
  this.project.textContent='· '+project;setTooltip(this.project, state.context?.checkoutId);
  this.branchName.textContent=state.context?.branch??this.dependencies.t('branch.local');
  setTooltip(this.branch, state.context?.branch, this.branchName);
  this.branch.setAttribute('aria-description',state.rebase?this.dependencies.t('branch.rebase'):'');this.rebase.hidden=!!state.retro||!state.rebase;
  this.branch.disabled=!state.context||state.busy||state.locked||state.stale||state.editing;
  this.actionButton.disabled=!state.context||state.busy||state.locked||state.stale||state.editing;
  this.historyButton.disabled=state.editing;this.settingsButton.disabled=state.editing;this.menuButton.disabled=state.editing;
  if(!state.editing&&previous?.editing&&this.editFromMenu){this.editFromMenu=false;this.menuButton.focus({preventScroll:true});}
  this.actionButton.setAttribute('aria-pressed',String(state.catalogOpen));this.historyButton.setAttribute('aria-pressed',String(state.historyOpen));
  const activity=state.activity,attention=activity?.needsInput?'input':activity?.status??'ready';
  this.status.dataset.status=state.locked?'locked':state.editing?'editing':attention;
  this.status.disabled=!activity||state.editing||state.locked;
  this.status.textContent=state.editing?this.dependencies.t('chrome.editing'):state.locked?this.dependencies.t('chrome.locked'):activity?activity.title+' · '+this.dependencies.t(activity.needsInput?'notification.input':activity.status):state.context?state.progress??this.dependencies.t('ready'):this.dependencies.t('chrome.noProject');
  setTooltip(this.status, this.status.textContent, this.status);
  this.updateSwitch();
  this.fitPopup();
  if(this.opened==='context')this.renderContext();
  if(this.opened==='settings')this.updateSettings();
 }

 /** Native setup and theme saving have independent admission states. */
 private updateSettings(){
  const state=this.state,t=this.dependencies.t,importing=!!state?.profileImport?.importing;
  const unavailable=state?.busy||state?.setupPending||importing||state?.stale;
  for(const [operation,control] of this.setupButtons){
   control.disabled=operation!=='appearance'&&(!!unavailable||(!state?.context&&operation!=='profile'&&operation!=='notifications'));
  }
  const error=state?.setupError||(state?.profileImport?.failed?t('profile.import.retry'):'');
  const message=importing?t('profile.import.loading'):state?.setupPending?t('setup.opening'):error;
  this.setupMessage.textContent=message;
  this.setupMessage.hidden=!message;
  this.setupMessage.classList.toggle('failed',!!error&&!importing&&!state?.setupPending);
  if(this.setupTrigger&&!this.setupTrigger.disabled){
   if(document.activeElement===document.body)this.setupTrigger.focus({preventScroll:true});
   this.setupTrigger=null;
  }
 }

 /** Moving the existing preference keeps its pending save and shared checkout setting intact. */
 toggleBranches(){
  const opened=this.toggle('branches',this.branch);
  if(opened){
   this.rebaseControl.hidden=true;
   this.branchBody.insertBefore(this.dependencies.preference,this.rebaseHelp);
   this.dependencies.preference.querySelector('input')?.setAttribute('aria-describedby',this.rebaseHelp.id);
   this.branchViewport.scrollTop=0;this.renderBranches();this.fitPopup();
  }
  return opened;
 }

 /** A closed or reopened chooser does not receive an earlier list response. */
 beginBranchLoad(){
  this.branchLoading=true;this.originLoading=false;this.branchError='';this.branchRequestError='';this.updateSwitch();
  return ++this.branchRevision;
 }
 setBranches(revision:number,choices:BranchChoice[],error='',originLoading=false){
  if(this.opened!=='branches'||revision!==this.branchRevision)return false;
  const wasRetry=document.activeElement===this.branchRetry;
  this.branchLoading=false;this.originLoading=originLoading;this.branchError=error;
  this.branchChoices=choices;
  this.renderBranches();
  if(wasRetry)this.search.focus({preventScroll:true});
  return true;
 }
 showBranchError(message:string){
  if(this.opened!=='branches')return false;
  this.branchRequestError=message;this.updateSwitch();return true;
 }
 closeBranches(){if(this.opened==='branches')this.close();}
 close(restoreFocus=true){
  if(!this.opened)return;
  if(this.opened==='branches'){
   this.branchRevision++;this.branchLoading=false;this.originLoading=false;this.branchError='';this.branchRequestError='';
   this.rebaseControl.hidden=false;
   this.dependencies.preference.querySelector('input')?.removeAttribute('aria-describedby');
   if(this.state?.retro)this.rebaseControl.prepend(this.dependencies.preference);
  }
  const trigger=this.trigger;this.opened=null;this.setupTrigger=null;this.setupMessage.hidden=true;this.popup.getAnimations().forEach(a=>a.cancel());this.popup.hidden=true;this.host.classList.remove('appearance-only');this.host.hidden=false;trigger?.setAttribute('aria-expanded','false');
  if(restoreFocus&&trigger&&!trigger.disabled)trigger.focus({preventScroll:this.host.contains(trigger)});
 }

 /** Onboarding actions in an empty tile open the same settings as the toolbar. */
 openSettings(trigger:HTMLButtonElement){
  if(this.opened==='settings')return;
  trigger.setAttribute('aria-controls',this.popup.id);
  if(this.toggle('settings',trigger))this.popup.scrollIntoView({block:'nearest',inline:'nearest'});
 }

 showAppearance(host:HTMLElement){
  const trigger=this.opened==='settings'?(this.trigger??this.settingsButton):this.settingsButton;
  if(this.opened!=='settings')this.close(false);
  this.opened='appearance';this.trigger=trigger;this.setupTrigger=null;this.setupMessage.hidden=true;
  this.popup.hidden=false;this.host.hidden=false;this.popup.dataset.popup='appearance';
  this.trigger.setAttribute('aria-expanded','true');
  const title=this.dependencies.t('setup.appearance');
  this.popupTitle.textContent=title;this.popup.setAttribute('aria-label',title);
  this.popupBody.replaceChildren(host);
  this.popupBody.scrollTop=0;
  this.fitPopup();
  fadePopup(this.popup);
  const focus=host.querySelector<HTMLElement>('[tabindex="0"]:not(:disabled)')??this.popup.querySelector<HTMLElement>('.chrome-close');
  focus?.focus({preventScroll:true});
  focus?.scrollIntoView({block:'nearest',inline:'nearest'});
 }
 private iconButton(name:string|null,label:string,action:()=>void){const b=this.textButton(label,action);b.className='chrome-icon-button';b.setAttribute('aria-label',label);setTooltip(b, label);if(name)b.replaceChildren(icon(name));return b;}
 private textButton(label:string,action:()=>void){const b=node('button','',label);b.type='button';b.onclick=action;return b;}
 private toggle(kind:Popup,trigger:HTMLButtonElement){
  if(this.opened===kind){this.close();return false;}
  this.close(false);this.opened=kind;this.trigger=trigger;this.popup.hidden=false;trigger.setAttribute('aria-expanded','true');
  this.popup.dataset.popup=kind;
  this.popupBody.tabIndex=kind==='context'?0:-1;
  const title=this.dependencies.t(kind==='branches'?'branch.picker.title':kind==='context'?'context.details':kind==='settings'?'settings':'chrome.menu');
  this.popupTitle.textContent=title;this.popup.setAttribute('aria-label',title);this.popupBody.replaceChildren();fadePopup(this.popup);
  if(kind==='branches')this.popupBody.append(this.branchFrame);
  if(kind==='context')this.renderContext(true);
  if(kind==='settings')this.popupBody.append(...this.setupButtons.values(),this.about.host);
  if(kind==='menu')this.renderMenu();
  if(this.state)this.update(this.state);
  this.popupBody.scrollTop=0;
  const target=this.popupBody.querySelector<HTMLElement>('input,select,button:not(:disabled)')??this.popup.querySelector<HTMLElement>('.chrome-close');
  target?.focus({preventScroll:true});return true;
 }
 /** The same three commands are available through the Codex and OpenCode transports. */
 private renderMenu(){
  const commands=[
   ['refresh',()=>{this.close();this.dependencies.refresh();}],
   ['context.details',()=>this.toggle('context',this.menuButton)],
   ['layout.edit',()=>{
    this.close();this.dependencies.edit(true);this.editFromMenu=!!this.state?.editing;
   }],
  ] as const;
  for(const [label,run] of commands){
   const button=this.textButton(this.dependencies.t(label),run);
   button.className='chrome-menu-command';
   this.popupBody.append(button);
  }
 }
 private renderBranches(){
  const previous=this.select.value,query=this.search.value.trim().toLocaleLowerCase();
  const focused=document.activeElement instanceof HTMLButtonElement&&this.branchOptions.contains(document.activeElement)
   ?document.activeElement.dataset.branch:undefined;
  const current=this.state?.context?.branch;
  const list=this.branchChoices.filter(branch=>((branch.isRemote?'origin/':'')+branch.name).toLocaleLowerCase().includes(query));
  list.sort((a,b)=>Number(!b.isRemote&&b.name===current)-Number(!a.isRemote&&a.name===current));
  const options=document.createDocumentFragment(),rows=document.createDocumentFragment();
  let focusedRow:HTMLButtonElement|undefined;
  options.append(new Option(this.dependencies.t('branch.choose'),''));
  for(const branch of list){
   options.append(new Option(branch.name,branch.id));
   const row=this.textButton('',()=>{this.select.value=branch.id;this.updateSwitch();});
   row.className='chrome-branch-option';row.dataset.branch=branch.id;row.setAttribute('role','option');
   const marker=node('span','chrome-branch-marker');marker.dataset.source=branch.isRemote?'origin':'local';marker.setAttribute('aria-hidden','true');
   const name=node('span','chrome-branch-option-name',branch.name);
   row.append(marker,name,node('span','chrome-branch-source',branch.isRemote?'origin':'local'));
   setTooltip(row, (branch.isRemote?'origin/':'')+branch.name, name);
   row.setAttribute('aria-current',String(!branch.isRemote&&branch.name===current));
   if(branch.id===focused)focusedRow=row;
   rows.append(row);
  }
  this.select.replaceChildren(options);
  if(list.some(branch=>branch.id===previous))this.select.value=previous;
  this.branchOptions.replaceChildren(rows);
  this.updateSwitch();
  if(focused)(focusedRow??this.search).focus({preventScroll:true});
 }
 private updateSwitch(){
  const state=this.state,t=this.dependencies.t,operation=state?.branchOperation;
  const switching=!!operation?.holdsCheckout&&operation.checkout===state?.context?.checkoutId;
  const operationError=operation?.phase==='failed'&&operation.checkout===state?.context?.checkoutId&&
   !!this.select.value&&(operation.selectionID??operation.targetBranch)===this.select.value?operation.error:undefined;
  const blocked=!state?.context||state.busy||state.locked||state.stale||state.editing;
  this.currentBranch.textContent=state?.context?t('branch.picker.current')+' '+state.context.branch:'';
  this.branchMessage.textContent=switching?t('branch.picker.switching')+' '+operation.targetBranch+' · '+t('branch.phase.'+operation.phase)
   :this.branchLoading?t('branch.picker.loading'):this.branchRequestError||operationError||this.branchError||
    (this.originLoading?t('branch.picker.loadingOrigin'):!this.branchOptions.childElementCount?t('branch.picker.empty'):'');
  this.branchMessage.hidden=!this.branchMessage.textContent;
  this.branchMessage.classList.toggle('error',!!(this.branchError||this.branchRequestError||operationError)&&!switching);
  this.branchRetry.hidden=!this.branchError||switching;
  this.branchRetry.disabled=blocked||this.branchLoading||this.originLoading;
  this.branchCancel.hidden=!switching||!!operation.ownerThreadID||operation.phase==='needsReview';
  this.branchCancel.disabled=!!state?.busy;
  this.branchOptions.hidden=switching||this.branchLoading;
  this.search.disabled=switching;this.select.disabled=blocked;
  this.switchButton.hidden=switching;this.switchButton.disabled=blocked||this.branchLoading||!this.select.value;
  this.branchOptions.querySelectorAll<HTMLButtonElement>('button').forEach(row=>{row.disabled=blocked;row.setAttribute('aria-selected',String(row.dataset.branch===this.select.value));});
 }
 private fitPopup(){
  const branches=this.opened==='branches';
  if(!this.opened)return;
  const available=Math.max(0,Math.floor(innerHeight-this.popup.getBoundingClientRect().top-8));
  const property=branches?'--branch-picker-height':'--settings-popover-height';
  const height=Math.min(branches?400:480,available)+'px';
  if(this.popup.style.getPropertyValue(property)!==height)this.popup.style.setProperty(property,height);
  if(branches)this.branchRail.update();
 }
 private renderContext(force=false){
  const context=this.state?.context,signature=JSON.stringify([context,this.state?.needsBinding]);if(!force&&signature===this.contextSignature)return;
  const restoreFocus=document.activeElement!==this.popupBody&&this.popupBody.contains(document.activeElement);
  this.contextSignature=signature;const dl=node('dl','chrome-context');
  for(const [title,value]of [[this.dependencies.t('chrome.checkout'),context?.checkoutId],[this.dependencies.t('branch.local'),context?.branch],['Xcode',context?.xcode],[this.dependencies.t('chrome.sha'),context?.sha],[this.dependencies.t('chrome.profile'),[context?.profileID,context?.profileRevision].filter(Boolean).join(' · ')]])if(value)dl.append(node('dt','',title),node('dd','',value));
  this.popupBody.replaceChildren(dl);
  if(!context||this.state?.needsBinding){
   const message=node('p','',this.dependencies.t('chrome.noProject'));message.className='chrome-context-status';
   this.popupBody.append(message,this.textButton(this.dependencies.t('binding.request'),this.dependencies.bind));
  }
  if(restoreFocus)(this.popupBody.querySelector('button')??this.popup.querySelector<HTMLButtonElement>('.chrome-close'))?.focus({preventScroll:true});
 }
}
