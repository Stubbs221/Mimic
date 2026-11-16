// Created by Василий Маслов on 06.10.2026.
import {setTooltip} from './ui-kit';
import {ciAnalysisMark,ciIdentity,ciDisplayID,renderCompactCI,type CICompactSummary} from './ci-compact';
import {ciRunKey,repairProgress,type CIRepairState,type CIRepairControl} from './ci-repair';

type Check={id:number;name:string;status:string;url:string;stage?:string;allowFailure:boolean;child?:boolean};
export type CIInspection={summary:CICompactSummary;loadState:'loading'|'loaded'|'partial'|'failed';error?:string|null;commitTitle?:string|null;sha?:string|null;initiator?:string|null;jobs:Check[];bridges:Check[];gitlabURL?:string|null;jenkinsURL?:string|null;allureURL?:string|null};
type Translate=(key:string)=>string;
type CIFeed={runs:CICompactSummary[];tracked:{name:string;username:string}[];hasMore:boolean;loading:boolean;error?:string|null;loadedAt?:string|null};
type QueuedRun={id:string;branch:string;status:string;jenkinsURL?:string|null};

/** One panel owns its selection; only cache data is shared with the native owner. */
export class PanelCIView {
 readonly host=document.createElement('section');
 readonly launchHost=document.createElement('section');
 readonly connections=document.createElement('section');
 private readonly gitlab=document.createElement('section');
 private readonly account=document.createElement('p');
 private readonly queue=document.createElement('section');
 private readonly feed=document.createElement('section');
 private readonly feedMessage=document.createElement('div');
 private readonly more=document.createElement('button');
 private readonly tracked=document.createElement('details');
 private readonly trackedList=document.createElement('div');
 private readonly mainLink=document.createElement('div');
 private readonly back=document.createElement('button');
 private repairSignature='';
 private repairs:CIRepairState[]=[];
 private gitlabConfigured=true;
 private submitting=false;
 private submitError='';
 private readonly repair=document.createElement('div');
 private readonly excluded=new Set<number>();
 private readonly choices=document.createElement('div');
 private readonly overview=document.createElement('div');
 private readonly body=document.createElement('div');
 private readonly message=document.createElement('p');
 private readonly retry=document.createElement('button');
 private selected:CICompactSummary|null=null;
 private summaries:CICompactSummary[]=[];
 private owner='';
 private visible=false;
 private generation=0;
 private pending:number|null=null;
 private lastRequest=0;
 private data:CIInspection|null=null;
 private error='';
 private signature='';
 private informationOpen=false;
 private loadingFeed=false;
 private feedData:CIFeed|null=null;
 private feedError='';
 private feedLimit=3;
 private feedPending=false;
 private feedTimer:ReturnType<typeof setTimeout>|undefined;
 private feedLastRead=0;
 private compactSignature='';
 constructor(private tool:(name:string,args:Record<string,unknown>)=>Promise<any>,private t:Translate,private link:(label:string,url?:string)=>HTMLAnchorElement|null,private analyze:(summary:CICompactSummary,mode:'analyze'|'repairAndPush',selectedJobIDs?:number[])=>Promise<string>,private controlRepair:CIRepairControl){
  this.host.className='ci-inspection';this.choices.className='ci-run-choices';this.overview.className='ci-expanded-summary';this.body.className='ci-inspection-body';this.message.className='ci-inspection-message';
  this.overview.tabIndex=-1;
  this.overview.setAttribute('role','region');
  this.retry.type='button';this.retry.className='ci-secondary-action';this.retry.textContent=t('ci.feed.retry');this.retry.onclick=()=>void this.load(true);
  this.gitlab.className='ci-extended-group';this.gitlab.append(this.heading('GitLab'),this.account);
  this.account.className='muted';
  this.launchHost.className='ci-extended-group';this.launchHost.append(this.heading('Jenkins'));
  this.queue.className='ci-extended-group ci-queue-confirmed';this.queue.hidden=true;
  this.feed.className='ci-extended-group';this.feedMessage.setAttribute('role','status');
  this.more.type='button';this.more.className='ci-secondary-action';this.more.textContent=t('ci.feed.more');
  this.more.onclick=()=>{if(!this.feedPending&&!this.feedData?.loading&&this.feedLimit<99){this.feedLimit+=3;void this.loadFeed('more');}};
  const trackedTitle=document.createElement('summary');trackedTitle.textContent=t('ci.tracked.title');this.tracked.className='ci-tracked';this.tracked.append(trackedTitle,this.trackedList);
  this.feed.append(this.heading(t('ci.feed.title')),this.feedMessage,this.choices,this.more,this.tracked);
  this.mainLink.className='ci-extended-links';
  this.back.type='button';this.back.className='ci-secondary-action';this.back.textContent=t('ci.feed.title');this.back.onclick=()=>this.closeDetails();
  this.host.append(this.connections,this.gitlab,this.launchHost,this.queue,this.feed,this.overview,this.mainLink,this.message,this.retry,this.repair,this.body,this.back);
  this.host.addEventListener('click',event=>event.stopPropagation());
 }
 private heading(title:string){const heading=document.createElement('h3');heading.textContent=title;return heading;}
 setQueue(run?:QueuedRun|null){
  this.queue.hidden=this.selected!==null||run?.status!=='queued';
  const signature=JSON.stringify(run);
  if(this.queue.dataset.signature===signature)return;
  this.queue.dataset.signature=signature;this.queue.replaceChildren();
  if(run?.status!=='queued')return;
  this.queue.append(this.heading(this.t('ci.status.queued')));
  for(const [value,role] of [[this.t('ci.queue.accepted'),'ci-queue-accepted'],[run.branch,'muted'],[this.t('ci.queue.waiting'),'muted']]){
   const row=document.createElement('p');row.textContent=value;row.className=role;this.queue.append(row);
  }
  const jenkins=this.link(this.t('ci.open.jenkins'),run.jenkinsURL??undefined);
  if(jenkins){jenkins.className='ci-secondary-action';this.queue.append(jenkins);}
 }
 updateRepair(repairs:CIRepairState[]){
  this.repairs=repairs;
  this.renderRepair();
 }
 select(summary:CICompactSummary){
  const fromHistory=this.choices.contains(document.activeElement);
  if(!this.selected||ciRunKey(this.selected)!==ciRunKey(summary)){this.generation++;this.pending=null;this.lastRequest=0;this.data=null;this.error='';this.signature='';this.informationOpen=false;this.resetRepairSelection();}
  this.selected=summary;this.render();
  if(fromHistory)this.overview.focus();
  if(this.visible)void this.load();
 }
 update(summaries:CICompactSummary[],checkout:string|undefined,visible:boolean,loadingFeed=false,scope?:string,username?:string,gitlabConfigured=true){
  this.gitlabConfigured=gitlabConfigured;
  this.loadingFeed=loadingFeed;
  const owner=(checkout??'')+'\0'+(scope??summaries[0]?.scopeID??'');
  if(this.owner!==owner){
   clearTimeout(this.feedTimer);this.feedData=null;this.feedError='';this.feedLimit=3;this.feedPending=false;this.feedLastRead=0;
   this.resetRepairSelection();this.owner=owner;this.selected=null;this.data=null;this.error='';this.generation++;this.pending=null;this.lastRequest=0;this.signature='';
  }
  const compactSignature=JSON.stringify(summaries);
  if(this.compactSignature!==compactSignature){this.compactSignature=compactSignature;this.feedLastRead=0;}
  this.summaries=summaries;this.visible=visible;
  if(!this.visible)clearTimeout(this.feedTimer);
  this.account.textContent=username?'@'+username:'';this.account.hidden=!username;
  const newer=summaries.find(value=>this.selected&&ciIdentity(value)===ciIdentity(this.selected));if(newer)this.selected=newer;
  this.render();if(visible&&this.selected)void this.load();else if(visible&&checkout)void this.loadFeed();
 }
 tick(){if(this.visible&&this.selected)this.renderOverview(this.selected);}
 closeDetails(){
  if(!this.selected)return false;
  const identity=ciIdentity(this.selected);
  this.selected=null;this.data=null;this.error='';this.generation++;this.pending=null;this.lastRequest=0;this.signature='';this.resetRepairSelection();
  this.feedLastRead=0;
  this.render();void this.loadFeed();
  Array.from(this.choices.querySelectorAll<HTMLButtonElement>('button')).find(button=>button.dataset.identity===identity)?.focus();
  return true;
 }
 private async loadFeed(operation:'read'|'more'|'retry'='read'){
  if(!this.visible||!this.gitlabConfigured||this.selected||this.feedPending||operation==='read'&&Date.now()-this.feedLastRead<750)return;
  const owner=this.owner;
  this.feedPending=true;this.feedLastRead=Date.now();this.render();
  try{
   const result=await this.tool('panel_get_ci_feed',{limit:this.feedLimit,operation}) as CIFeed;
   if(this.owner!==owner)return;
   this.feedData=result;this.feedError='';
   if(result.loading&&this.visible&&!this.selected){
    clearTimeout(this.feedTimer);this.feedTimer=setTimeout(()=>void this.loadFeed(),800);
   }
  }catch(error){
   if(this.owner===owner)this.feedError=error instanceof Error?error.message:this.t('ci.feed.error');
  }finally{
   if(this.owner===owner){
    this.feedPending=false;this.render();
    if(this.feedLastRead===0)void this.loadFeed();
   }
  }
 }
 private async load(refresh=false){
  if(!this.visible||!this.selected||this.pending!==null||!refresh&&Date.now()-this.lastRequest<4000)return;
  const generation=this.generation,identity=ciIdentity(this.selected),owner=this.owner;
  this.pending=generation;this.lastRequest=Date.now();this.error='';this.render();
  try{
   const result=await this.tool('panel_get_ci_details',{identity,refresh}) as CIInspection;
   if(generation!==this.generation||owner!==this.owner||!this.selected||identity!==ciIdentity(this.selected))return;
   if(!result.summary||ciIdentity(result.summary)!==identity||result.summary.checkout!==this.selected.checkout)throw new Error(this.t('stale'));
   if(this.selected.pipelineID!=null&&result.summary.pipelineID!==this.selected.pipelineID)return;
   this.data=result;this.selected=result.summary;
  }catch(error){if(generation===this.generation&&owner===this.owner)this.error=error instanceof Error?error.message:this.t('error');}
  finally{if(this.pending===generation){this.pending=null;this.render();}}
 }
 private render(){
  const selected=this.selected;
  const options=this.feedData?.runs??this.summaries;
  this.feed.hidden=!!selected||!this.gitlabConfigured;this.gitlab.hidden=!!selected||!this.gitlabConfigured;
  this.connections.hidden=!!selected;this.launchHost.hidden=!!selected;this.queue.hidden=!!selected||!this.queue.childElementCount;
  this.account.hidden=!!selected||!this.account.textContent;
  for(const group of [this.overview,this.mainLink,this.back])group.hidden=!selected;
  this.renderRepair();
  const old=new Map(Array.from(this.choices.querySelectorAll<HTMLButtonElement>('button')).map(node=>[node.dataset.identity!,node]));
  const focused=(document.activeElement as HTMLElement|null)?.dataset.identity;
  let index=0;
  for(const summary of options){
   const identity=ciIdentity(summary);
   let button=old.get(identity);
   if(!button){button=document.createElement('button');button.type='button';button.className='ci-history-choice';button.dataset.identity=identity;}
   old.delete(identity);
   button.textContent=ciDisplayID(summary,this.t)+' · '+this.t('ci.status.'+summary.status);
   button.setAttribute('aria-label',ciDisplayID(summary,this.t)+' · '+this.t('ci.run.information'));button.onclick=()=>this.select(summary);
   button.dataset.status=summary.status;setTooltip(button,summary.branch);
   if(this.choices.children[index]!==button)this.choices.insertBefore(button,this.choices.children[index]??null);
   index++;
  }
  for(const node of old.values())node.remove();
  if(focused&&!selected&&document.activeElement===document.body)Array.from(this.choices.querySelectorAll<HTMLButtonElement>('button')).find(node=>node.dataset.identity===focused)?.focus({preventScroll:true});
  this.more.hidden=!this.feedData?.hasMore;this.more.setAttribute('aria-disabled',String(this.feedPending||!!this.feedData?.loading));
  this.renderFeedMessage(options.length>0);
  if(!selected){this.message.hidden=true;this.retry.hidden=true;this.body.hidden=true;return;}
  this.renderOverview(selected);
  const url=this.data?.gitlabURL??selected.gitlabURL;
  if(this.mainLink.dataset.url!==(url??'')){
   this.mainLink.dataset.url=url??'';const link=this.link(this.t('ci.open.gitlab'),url??undefined);
   if(link)link.className='ci-secondary-action';
   this.mainLink.replaceChildren(...(link?[link]:[]));
  }
  let initiator=this.overview.querySelector<HTMLElement>('.ci-initiator');if(!initiator){initiator=document.createElement('div');initiator.className='ci-initiator';this.overview.append(initiator);}initiator.textContent=this.data?.initiator??'';initiator.hidden=!initiator.textContent;
  this.body.hidden=false;
  const message=this.error||this.data?.error||(this.data?.loadState==='partial'?this.t('ci.checks.incomplete'):'');
  this.message.textContent=message;this.message.hidden=!message;this.retry.hidden=!this.error&&!this.data?.error&&this.data?.loadState!=='partial';this.retry.disabled=this.pending!==null;
  const signature=JSON.stringify([this.data,this.data?null:this.pending,selected?.startedAt,selected?.finishedAt]);if(signature===this.signature)return;this.signature=signature;this.body.replaceChildren();if(!this.data){if(this.pending!==null){const skeleton=document.createElement('div');skeleton.className='ci-skeleton';skeleton.setAttribute('aria-label',this.t('ci.loading'));for(let i=0;i<3;i++)skeleton.append(document.createElement('span'));this.body.append(skeleton);}return;}
  for(const child of [false,true]){
   const jobs=this.data.jobs.filter(job=>!!job.child===child);if(!jobs.length)continue;
   this.body.append(this.heading(this.t(child?'ci.children.jobs':'ci.checks.title')));
   for(const stage of [...new Set(jobs.map(job=>job.stage??''))]){
    if(stage){const title=document.createElement('h4');title.textContent=stage;this.body.append(title);}
    for(const job of jobs.filter(job=>(job.stage??'')===stage))this.check(job);
   }
  }
  if(this.data.bridges.length)this.body.append(this.heading(this.t('ci.children')));
  for(const bridge of this.data.bridges)this.check(bridge);
  const information=document.createElement('details'),caption=document.createElement('summary');caption.textContent=this.t('ci.run.information');information.append(caption);information.open=this.informationOpen;information.ontoggle=()=>{if(information.isConnected)this.informationOpen=information.open;};
  const metadata=document.createElement('div');information.append(metadata);
  for(const value of [this.data.commitTitle,this.data.sha])if(value){const p=document.createElement('p');p.textContent=value;if(value===this.data.sha)p.className='mono';metadata.append(p);}
  for(const [key,value] of [['ci.time.created',this.data.summary.createdAt],['ci.time.begin',this.data.summary.startedAt],['ci.time.finished',this.data.summary.finishedAt]])if(value){const p=document.createElement('p');p.textContent=this.t(key!)+' · '+new Date(value).toLocaleString();metadata.append(p);}
  this.body.append(information);
  const links=document.createElement('div');links.className='ci-extended-links';for(const [label,url] of [[this.t('ci.open.jenkins'),this.data.jenkinsURL],['Allure',this.data.allureURL]]){const a=this.link(label!,url??undefined);if(a){a.className='ci-secondary-action';links.append(a);}}if(links.childElementCount)this.body.append(links);
 }
 private resetRepairSelection(){
  this.excluded.clear();this.submitting=false;this.submitError='';
 }
 private renderRepair(){
  const selected=this.selected;
  const session=selected&&this.repairs.find(repair=>ciRunKey(repair.summary)===ciRunKey(selected));
  const jobs=selected&&this.data?.summary&&ciRunKey(this.data.summary)===ciRunKey(selected)
   ?this.data.summary.failedChecks??this.data.jobs.filter(job=>job.status==='failed'&&!job.allowFailure)
   :[];
  this.repair.hidden=!selected||!session&&!jobs.length;
  const signature=JSON.stringify([selected&&ciRunKey(selected),session,jobs,this.submitting,this.submitError]);
  if(signature===this.repairSignature)return;
  this.repairSignature=signature;
  const active=document.activeElement as HTMLElement|null;
  const focused=active&&this.repair.contains(active)?active.dataset.repairFocus??'heading':undefined;
  this.repair.replaceChildren();
  if(!selected||this.repair.hidden)return;
  if(session){
   this.repair.append(repairProgress(session,this.t,this.controlRepair));
  }else{
   const form=document.createElement('section');form.className='ci-repair-selection';
   form.append(this.heading(this.t('ci.analysis.title')));
   const context=document.createElement('p');context.className='muted';context.textContent=[selected.branch,selected.sha?.slice(0,8)].filter(Boolean).join(' · ');form.append(context);
   const actions=document.createElement('div');actions.className='ci-repair-actions';
   const updateActions=()=>{
    const disabled=!jobs.some(job=>!this.excluded.has(job.id));
    actions.querySelectorAll('button').forEach(button=>button.disabled=disabled);
   };
   for(const job of jobs){
    const row=document.createElement('label');row.className='ci-repair-job';
    const checkbox=document.createElement('input');checkbox.type='checkbox';checkbox.checked=!this.excluded.has(job.id);
    checkbox.dataset.repairFocus=String(job.id);checkbox.disabled=this.submitting;
    checkbox.onchange=()=>{if(checkbox.checked)this.excluded.delete(job.id);else this.excluded.add(job.id);updateActions();};
    row.append(checkbox,document.createTextNode(job.name));form.append(row);
   }
   const grant=document.createElement('p');grant.className='ci-repair-permission';grant.textContent=this.t('ci.repair.permission');form.append(grant);
   if(this.submitting){
    const status=document.createElement('p');status.className='ci-repair-stage active';status.setAttribute('role','status');status.textContent=this.t('ci.analysis.sending');form.append(status);
   }else{
    if(this.submitError){
     const message=document.createElement('p');message.className='ci-feedback-error';message.setAttribute('role','alert');message.textContent=this.submitError;form.append(message);
    }
    for(const mode of ['repairAndPush','analyze'] as const){
     const button=document.createElement('button');button.type='button';button.className='ci-ai';button.innerHTML=ciAnalysisMark;button.dataset.repairFocus=mode;
     const label=document.createElement('span');label.textContent=this.t(mode==='repairAndPush'?'ci.repair.fullAction':'ci.analysis.only');button.append(label);
     setTooltip(button,this.t(mode==='repairAndPush'?'ci.analysis.help':'ci.analysis.only.help'));
     button.onclick=async()=>{
      const ids=jobs.filter(job=>!this.excluded.has(job.id)).map(job=>job.id);
      if(!ids.length||this.submitting)return;
      const generation=this.generation;
      this.submitting=true;this.submitError='';this.renderRepair();
      try{await this.analyze(selected,mode,ids);}
      catch(error){if(generation===this.generation)this.submitError=error instanceof Error?error.message:this.t('ci.analysis.unavailable');}
      finally{
       if(generation===this.generation){
        this.submitting=false;this.renderRepair();
        if(document.activeElement===document.body)this.repair.querySelector<HTMLElement>('[data-repair-focus='+mode+']')?.focus({preventScroll:true});
       }
      }
     };
     actions.append(button);
    }
    updateActions();form.append(actions);
   }
   this.repair.append(form);
  }
  const heading=this.repair.querySelector('h3')!;
  heading.tabIndex=-1;
  if(focused&&document.activeElement===document.body){
   (this.repair.querySelector<HTMLElement>('[data-repair-focus="'+focused+'"]')??heading).focus({preventScroll:true});
  }
 }
 private renderOverview(summary:CICompactSummary){
  renderCompactCI(this.overview,summary,this.t);
  this.overview.setAttribute('aria-label',this.t('ci.run.information')+' · '+ciDisplayID(summary,this.t));
  if(summary.complete&&summary.completed!=null&&summary.total!=null&&summary.total>0){
   const count=this.overview.querySelector<HTMLElement>('.ci-compact-count');
   if(count)count.textContent=this.t('ci.checks.completed').replace('%d',String(summary.completed)).replace('%d',String(summary.total));
  }
 }
 private renderFeedMessage(hasRuns:boolean){
  const failure=this.feedError||this.feedData?.error,loading=this.feedPending||this.feedData?.loading||this.loadingFeed;
  const signature=JSON.stringify([failure,this.feedData?.loadedAt,!!loading,hasRuns,this.feedData?.tracked]);
  if(this.feedMessage.dataset.signature===signature)return;
  this.feedMessage.dataset.signature=signature;this.feedMessage.replaceChildren();this.trackedList.replaceChildren();
  const paragraph=(value:string,style='muted')=>{const line=document.createElement('p');line.textContent=value;line.className=style;return line;};
  if(failure){
   this.feedMessage.append(paragraph(this.t('ci.feed.error'),'ci-feed-error'),paragraph(failure));
   if(this.feedData?.loadedAt)this.feedMessage.append(paragraph(this.t('ci.feed.cached')+' · '+new Date(this.feedData.loadedAt).toLocaleTimeString(undefined,{hour:'2-digit',minute:'2-digit'})));
   const retry=document.createElement('button');retry.type='button';retry.className='ci-secondary-action';retry.textContent=this.t('ci.feed.retry');retry.disabled=!!loading;retry.onclick=()=>void this.loadFeed('retry');this.feedMessage.append(retry);
  } else if(!hasRuns){this.feedMessage.append(paragraph(this.t(loading?'ci.loading':'ci.compact.empty')));}
  const users=this.feedData?.tracked??[];
  for(const user of users)this.trackedList.append(paragraph(user.name+' · @'+user.username));
  if(!users.length)this.trackedList.append(paragraph(this.t('ci.tracked.none')));
 }
 private check(check:Check){
  const row=document.createElement('div');row.className='ci-detail-check';const name=this.link(check.name,check.url)??document.createElement('span');name.textContent=check.name;setTooltip(name, check.name);
  const state=document.createElement('span');state.className='status '+check.status;state.textContent=this.t('ci.status.'+check.status);if(check.allowFailure){const info=document.createElement('span');info.textContent='ⓘ';setTooltip(info, this.t(check.status==='failed'?'ci.job.allowedFailure':'ci.allowed.failure'));info.setAttribute('aria-label',(info.dataset.mimicTooltip ?? ''));row.append(info);}row.append(name,state);this.body.append(row);
  if(check.allowFailure&&check.status==='failed'){const note=document.createElement('p');note.textContent=this.t(check.status==='failed'?'ci.job.allowedFailure':'ci.allowed.failure');this.body.append(note);}
 }
}
