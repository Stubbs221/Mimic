//
//  ci-repair.ts
//  Mimic
//
//  Created by Василий Маслов on 29.10.2026.
import {setTooltip} from './ui-kit';
import {panelIsHidden} from './panel-visibility';
import {ciIdentity,type CICompactSummary} from './ci-compact';

export type CIRepairState={
 id:string;mode:'analyze'|'repairAndPush';stage:string;summary:CICompactSummary;
 branch:string;sha?:string|null;error?:string|null;commit?:string|null;sending:boolean;
 deliveryFailed:boolean;canResume:boolean;canStop:boolean;
 jobs:{id:number;name:string;retried:boolean;passed?:number|null}[];
};
export type CIRepairControl=(sessionID:string,operation:'resume'|'stop')=>Promise<void>;
export const ciRunKey=(summary:CICompactSummary)=>summary.checkout+'\0'+ciIdentity(summary);
type Tool=(name:string,args:Record<string,unknown>)=>Promise<any>;

/** The native reservation is durable before sendMessage. Unknown delivery is never sent twice by polling. */
export class CIRepairDelivery {
 private pending=false;
 constructor(private tool:Tool,private canSend:()=>boolean,private send:(prompt:string)=>Promise<void>){}
 async tick(expectedID?:string):Promise<boolean|null>{
  if(this.pending)return null;this.pending=true;
  try{
   const delivery=await this.tool('panel_ci_delivery',{canSend:this.canSend()&&!panelIsHidden()});
   if(!delivery?.sessionID)return null;
   let sent=false;
   try{
    if(this.canSend()&&!panelIsHidden()){
     await this.send(delivery.prompt);
     sent=true;
    }
   }catch{/* An uncertain delivery is recorded once and awaits an explicit user action. */}
   finally{await this.tool('panel_ci_delivery_result',{sessionID:delivery.sessionID,sent});}
   return delivery.sessionID===expectedID?sent:null;
  }catch{if(expectedID)return false;return null;}
  finally{this.pending=false;}
 }
}

function stageKey(repair:CIRepairState){
 const stage=repair.mode==='analyze'&&repair.stage==='verification'?'analysisVerification':repair.stage;
 return repair.sending?'ci.analysis.sending':repair.deliveryFailed?'ci.analysis.deliveryError':'ci.repair.stage.'+stage;
}

/** Show per-job local evidence, the saved blocker and the independently pending remote result. */
export function repairProgress(repair:CIRepairState,t:(key:string)=>string,control:CIRepairControl){
 const host=document.createElement('section');host.className='ci-repair-progress';
 const append=(tag:string,value:string,style='')=>{
  const node=document.createElement(tag);node.textContent=value;node.className=style;host.append(node);return node;
 };
 append('h3',t(repair.mode==='analyze'?'ci.repair.analysisTitle':'ci.analysis.title'));
 append('p',[repair.branch,repair.sha?.slice(0,8)].filter(Boolean).join(' · '),'muted');
 if(!repair.deliveryFailed){
  const tone=repair.canResume?'warning':['pushed','analyzed','noChanges'].includes(repair.stage)?'success':'active';
  append('p',t(stageKey(repair)),'ci-repair-stage '+tone).setAttribute('role','status');
 }
 if(!repair.sending&&!repair.deliveryFailed){
  for(const job of repair.jobs){
   const evidence=job.retried?t('ci.repair.retried'):job.passed!=null?'Local PASS · '+job.passed:t('ci.repair.pending');
   append('p',job.name+' · '+evidence,job.passed!=null?'ci-feedback-success':'muted');
  }
 }
 if(repair.commit)append('p','Commit · '+repair.commit,'mono');
 const error=repair.deliveryFailed?t('ci.analysis.unavailable'):repair.sending?null:repair.error;
 if(error)append('p',error,'ci-feedback-error').setAttribute('role','alert');
 if(repair.stage==='pushed')append('p',t('ci.repair.ciPending'),'muted');
 const actions=document.createElement('div');actions.className='ci-repair-actions';
 const feedback=document.createElement('p');feedback.className='ci-feedback-error';feedback.setAttribute('role','alert');feedback.hidden=true;
 for(const operation of ['resume','stop'] as const){
  if(operation==='resume'&&!repair.canResume||operation==='stop'&&!repair.canStop)continue;
  const button=document.createElement('button');button.type='button';button.className='ci-secondary-action'+(operation==='resume'&&!repair.deliveryFailed?' primary':'');
  button.dataset.repairFocus=operation;
  button.textContent=t(operation==='resume'?(repair.deliveryFailed?'ci.repair.checkConnection':'ci.repair.resume'):'stop');
  button.onclick=async()=>{
   const buttons=Array.from(actions.querySelectorAll('button'));
   for(const action of buttons)action.disabled=true;feedback.hidden=true;
   try{await control(repair.id,operation);}
   catch(error){feedback.textContent=error instanceof Error?error.message:t('ci.analysis.unavailable');feedback.hidden=false;}
   finally{for(const action of buttons)action.disabled=false;}
  };
  actions.append(button);
 }
 if(actions.childElementCount)host.append(actions,feedback);
 return host;
}

/** Replace the status and action only for the run pinned to this checkout. */
export function renderRepairCompact(host:HTMLElement,repairs:CIRepairState[],t:(key:string)=>string,control:CIRepairControl){
 for(const repair of repairs){
  const identity=ciIdentity(repair.summary);
  const card=Array.from(host.querySelectorAll<HTMLElement>('.ci-run-card')).find(n=>n.dataset.ciIdentity===identity&&n.dataset.ciCheckout===repair.summary.checkout);
  if(!card)continue;
  const status=card.querySelector<HTMLElement>('.ci-compact-current');
  if(status){
   const stage=t(stageKey(repair));status.textContent=stage;status.hidden=false;setTooltip(status,stage);
  }
  const action=card.querySelector<HTMLButtonElement>('.ci-ai');
  if(!action||!(repair.sending||repair.canResume||repair.canStop))continue;
  const title=t(repair.sending?'ci.analysis.sendingCompact':repair.canResume?'ci.repair.resume':'stop');
  const label=action.querySelector('span');if(label)label.textContent=title;
  action.setAttribute('aria-label',title);
  setTooltip(action,repair.deliveryFailed?t('ci.analysis.unavailable'):repair.error??t(stageKey(repair)));
  if(repair.sending){action.disabled=true;continue;}
  action.onclick=event=>{
   event.stopPropagation();if(action.dataset.pending==='true')return;
   action.dataset.pending='true';action.setAttribute('aria-busy','true');
   void (async()=>{
    try{await control(repair.id,repair.canResume?'resume':'stop');}
    catch(error){
     let feedback=card.querySelector<HTMLElement>('.ci-ai-message');
     if(!feedback){feedback=document.createElement('div');feedback.className='ci-ai-message';feedback.setAttribute('role','alert');card.append(feedback);}
     feedback.textContent=error instanceof Error?error.message:t('ci.analysis.unavailable');feedback.hidden=false;
    }finally{action.dataset.pending='false';action.removeAttribute('aria-busy');}
   })();
  };
 }
}
