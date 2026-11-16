// Created by Василий Маслов on 29.10.2026.
export type PanelLifecycle = {instanceID:string;updateReserved:boolean};

/** Action failures survive polling; lifecycle failures expire when their native owner changes state. */
export class PanelFeedback {
 private failure:{message:string;code:string;context:string;instanceID?:string}|null=null;
 set(message:string,code:string,context:string,lifecycle?:PanelLifecycle){this.failure={message,code,context,instanceID:lifecycle?.instanceID};}
 clear(){this.failure=null;}
 accept(context:string,lifecycle?:PanelLifecycle){
  const failure=this.failure;if(!failure)return;
  if(failure.context!==context||failure.code==='updating'&&(!lifecycle?.updateReserved||!!failure.instanceID&&failure.instanceID!==lifecycle.instanceID))this.clear();
 }
 message(stale=false){return stale&&this.failure?.code==='updating'?'':this.failure?.message??'';}
}
