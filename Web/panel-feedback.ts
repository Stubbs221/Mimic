// Created by Василий Маслов on 29.10.2026.
export type PanelLifecycle = {instanceID:string;updateReserved:boolean};

/** Action failures survive polling; lifecycle failures expire when their native owner changes state. */
export class PanelFeedback {
 private failure:{message:string;code:string;context:string;instanceID?:string}|null=null;
 set(message:string,code:string,context:string,lifecycle?:PanelLifecycle){this.failure={message,code,context,instanceID:lifecycle?.instanceID};}
 /** A completed attempt may clear only the failure that preceded it. */
 currentFailure(){return this.failure;}
 clear(failure=this.failure){if(failure===this.failure)this.failure=null;}
 accept(context:string,lifecycle?:PanelLifecycle){
  const failure=this.failure;if(!failure)return;
  if(failure.context!==context||failure.code==='updating'&&(!lifecycle?.updateReserved||!!failure.instanceID&&failure.instanceID!==lifecycle.instanceID))this.clear();
 }
 message(stale=false){return stale&&this.failure?.code==='updating'?'':this.failure?.message??'';}
}

export type TaskNotice={id:string;taskID:string;title:string;body:string};
type TaskStatus={id:string;status:string;title:string;needsInput?:boolean};

/** Server events remain visible between polls. Older helpers fall back to transitions in their task snapshots. */
export class PanelTaskFeedback {
 private scope:string|undefined;
 private latest:{taskID:string;text:string;input:boolean}|undefined;
 private statuses=new Map<string,string>();
 private previousEvents=new Set<string>();

 accept(scope:string,events:TaskNotice[]|undefined,records:TaskStatus[],t:(key:string)=>string){
  if(this.scope!==scope){
   this.scope=scope;this.latest=undefined;this.statuses.clear();this.previousEvents.clear();
  }
  const current=new Map(records.map(item=>[item.id,item.needsInput?'input':item.status.toLowerCase()]));
  if(this.latest?.input){
   const status=current.get(this.latest.taskID);
   if(status&&status!=='input')this.latest=undefined;
  }
  if(events){
   for(const event of events){
    if(this.previousEvents.has(event.id))continue;
    this.latest={taskID:event.taskID,text:[event.title,event.body].filter(Boolean).join(' · '),input:event.title===t('panel.feedback.input')};
   }
   this.previousEvents=new Set(events.map(event=>event.id));
  }else{
   this.previousEvents.clear();
   for(const item of records){
    const status=current.get(item.id),previous=this.statuses.get(item.id);
    if(!previous||previous===status)continue;
    const key=status==='input'?'input':status==='success'||status==='succeeded'?'completed'
     :status&&['failed','failure','interrupted','unknown'].includes(status)?'failed':null;
    if(key)this.latest={taskID:item.id,text:[t('panel.feedback.'+key),item.title].filter(Boolean).join(' · '),input:key==='input'};
   }
  }
  this.statuses=current;
 }
 message(){return this.latest?.text??'';}
}
