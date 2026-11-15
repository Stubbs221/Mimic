// Created by Василий Маслов on 15.11.2026.
function node<K extends keyof HTMLElementTagNameMap>(tag:K,className:string,text=''):HTMLElementTagNameMap[K] {
 const element=document.createElement(tag);
 element.className=className;
 element.textContent=text;
 return element;
}

export type CleanupTool = 'derivedDataCleanup' | 'fullCleanup';
type Measurement = {unit:'entries'|'caches'|'steps';completed:number;total:number};
type Active = {id:string;toolID:CleanupTool;phase:string;canCancel:boolean;progress?:Measurement};
type Result = {id:string;toolID:CleanupTool;status:string;finishedAtMS:number};
export type CleanupState = {busyElsewhere:boolean;active?:Active;result?:Result};
type LaunchState = {available:boolean;help:string};
type Mode = 'ready'|'active'|'elsewhere'|'result';

const resultDurationMS = 4000;
const marks:Record<string,string>={succeeded:'✓',cancelled:'−',failed:'!',interrupted:'!'};

/** A retained tile displays native activity. Only the result timer belongs to this view. */
export class CleanupCard {
 readonly host=node('div','cleanup-card');
 private readonly ready=node('div','cleanup-screen cleanup-ready');
 private readonly active=node('div','cleanup-screen cleanup-active');
 private readonly elsewhere=node('div','cleanup-screen cleanup-elsewhere');
 private readonly result=node('div','cleanup-screen cleanup-result');
 private readonly command=node('strong','cleanup-heading');
 private readonly phase=node('span','cleanup-phase');
 private readonly meter=node('progress','cleanup-meter');
 private readonly count=node('span','cleanup-count');
 private readonly cancel=node('button','cleanup-cancel');
 private readonly outcome=node('strong','cleanup-outcome');
 private readonly finishedTool=node('span','cleanup-finished-tool');
 private readonly launchers=new Map<CleanupTool,HTMLButtonElement>();
 private mode:Mode='ready';
 private activity?:Active;
 private shownResult?:Result;
 private scope?:string;
 private lastResultID?:string;
 private timer?:ReturnType<typeof setTimeout>;

 constructor(
  private readonly t:(key:string)=>string,
  run:(tool:CleanupTool)=>void,
  cancel:(id:string)=>void
 ){
  const title=node('strong','cleanup-heading cleanup-native-heading',t('block.cleanup'));
  const commands=node('div','cleanup-commands');
  for(const id of ['derivedDataCleanup','fullCleanup'] as const){
   const button=node('button','cleanup-launch');
   button.type='button';button.dataset.cleanupTool=id;
   const text=node('span','cleanup-label',this.name(id));
   button.append(text);
   if(id==='fullCleanup')button.append(node('span','cleanup-short',t('cleanup.full.short')));
   button.setAttribute('aria-label',this.name(id));button.onclick=()=>run(id);
   this.launchers.set(id,button);commands.append(button);
  }
  this.ready.append(title,commands);
  this.phase.setAttribute('role','status');
  this.meter.max=1;this.meter.value=0;this.meter.setAttribute('aria-label',t('cleanup.progress'));
  this.cancel.type='button';this.cancel.textContent=t('cleanup.cancel');
  this.cancel.onclick=()=>{if(this.activity?.canCancel)cancel(this.activity.id);};
  const work=node('div','cleanup-work');work.append(this.phase,this.meter,this.count);
  this.active.append(this.command,work,this.cancel);
  this.elsewhere.textContent=t('cleanup.otherCheckout');
  this.elsewhere.setAttribute('role','status');
  this.result.setAttribute('role','status');this.result.tabIndex=-1;
  this.result.append(this.outcome,this.finishedTool);
  this.host.append(this.ready,this.active,this.elsewhere,this.result);
  this.setMode('ready');
 }

 update(scope:string, state:CleanupState|undefined, visible:boolean, unavailable:boolean, launches:Record<CleanupTool,LaunchState>){
  const result=state?.result;
  const withinScope=this.scope===scope;
  this.scope=scope;
  this.activity=state?.active;
  if(!visible||!withinScope||this.activity||state?.busyElsewhere)this.clearResult();
  else if(result&&result.id!==this.lastResultID&&Date.now()-result.finishedAtMS<resultDurationMS){
   this.clearResult();
   this.shownResult=result;
   this.timer=setTimeout(()=>{
    if(this.shownResult?.id!==result.id)return;
    this.clearResult();this.setMode('ready',true);
   },resultDurationMS);
  }
  this.lastResultID=result?.id;
  for(const [id,button]of this.launchers){
   button.disabled=unavailable||!launches[id].available;
   button.title=launches[id].help;button.setAttribute('aria-description',launches[id].help);
  }
  if(this.activity)this.renderActivity(this.activity,unavailable);
  if(this.shownResult){
   const {status,toolID}=this.shownResult;
   this.outcome.dataset.status=status;
   const label=(marks[status]??'!')+' '+this.t(status);
   if(this.outcome.textContent!==label)this.outcome.textContent=label;
   this.finishedTool.textContent=this.name(toolID);
  }
  this.setMode(this.activity?'active':state?.busyElsewhere?'elsewhere':this.shownResult?'result':'ready');
 }

 hide(){this.clearResult();this.scope=undefined;}

 private name(tool:CleanupTool){return this.t(tool==='derivedDataCleanup'?'block.derivedDataCleanup':'tool.name.fullCleanup');}

 private renderActivity(activity:Active, unavailable:boolean){
  this.command.textContent=this.name(activity.toolID);
  const phase=this.t('cleanup.phase.'+activity.phase);
  if(this.phase.textContent!==phase)this.phase.textContent=phase;
  this.cancel.disabled=unavailable||!activity.canCancel;
  const measured=activity.phase==='running'?activity.progress:undefined;
  this.meter.hidden=activity.phase!=='running';
  this.meter.max=measured?.total??1;
  this.meter.value=measured?.completed??0;
  this.count.textContent=measured?measured.completed+' '+this.t('cleanup.progress.of')+' '+measured.total+' '+this.t('cleanup.progress.'+measured.unit):'';
  this.count.hidden=!measured;
  this.meter.setAttribute('aria-valuetext',this.count.textContent||this.phase.textContent);
 }

 private clearResult(){clearTimeout(this.timer);this.shownResult=undefined;}

 private setMode(next:Mode,fade=false){
  const screens={ready:this.ready,active:this.active,elsewhere:this.elsewhere,result:this.result};
  const focused=this.mode!==next&&screens[this.mode].contains(document.activeElement);
  if(this.mode!==next)this.host.toggleAttribute('data-fading',fade);
  this.mode=next;
  for(const [mode,screen]of Object.entries(screens)){
   screen.toggleAttribute('data-visible',mode===next);
   screen.inert=mode!==next;
  }
  if(!focused)return;
  if(next==='active'&&!this.cancel.disabled)this.cancel.focus({preventScroll:true});
  else if(next==='result')this.result.focus({preventScroll:true});
  else if(next==='ready')[...this.launchers.values()].find(button=>!button.disabled)?.focus({preventScroll:true});
 }
}
