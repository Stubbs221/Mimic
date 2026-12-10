// Created by Василий Маслов on 07.10.2026.
import {setTooltip} from './ui-kit';
type WorktreeRelease={token:string;path:string;commonDirectory:string;branch:string;head:string;blockers:string[];released?:boolean;archiveThreadID?:string|null;mimicOwned?:boolean;archived?:boolean};
export type BranchOperation={id:string;checkout:string;sourceBranch:string;targetBranch:string;selectionID?:string;phase:string;holdsCheckout:boolean;delivery:string;ownerThreadID?:string|null;stashName?:string|null;stashSHA?:string|null;rebaseBackupRef?:string|null;completedAt?:number|null;error?:string|null;worktreeRelease?:WorktreeRelease|null};
type BranchState={context:{checkoutId:string}|null;branchRebase?:boolean;branchSwitch?:BranchOperation|null;checkoutLocked?:boolean};
type Dependencies={tool:(name:string,args?:Record<string,unknown>)=>Promise<any>;t:(key:string)=>string;refresh:()=>Promise<void>;open:(url:string)=>Promise<unknown>;error:(error:unknown)=>void};

/** DOM identity survives polling. Opening a conflict in Codex requires a separate click. */
export class BranchSwitchPanel {
 readonly preference=document.createElement('label');
 readonly checkbox=document.createElement('input');
 readonly status=document.createElement('div');
 private readonly text=document.createElement('span');
 private readonly detail=document.createElement('span');
 private readonly backup=document.createElement('span');
 private readonly openButton=document.createElement('button');
 private readonly cancelButton=document.createElement('button');
 private readonly releaseHost=document.createElement('div');
 private readonly releaseBranch=document.createElement('div');
 private readonly releasePath=document.createElement('div');
 private readonly releaseMessage=document.createElement('div');
 private readonly releaseButton=document.createElement('button');
 private readonly archiveButton=document.createElement('button');
 private readonly archiveHelp=document.createElement('div');
 private readonly confirmation=document.createElement('div');
 private readonly confirmPath=document.createElement('p');
 private readonly acknowledge=document.createElement('input');
 private readonly confirmButton=document.createElement('button');
 private readonly confirmError=document.createElement('p');
 private confirmationToken='';
 private submitting=false;
 private state:BranchState={context:null};
 private openingConflict=false;
 private saving=false;
 private successTimer:ReturnType<typeof setTimeout>|undefined;
 constructor(private readonly dependencies:Dependencies){
  const {t}=dependencies;
  this.preference.className='branch-rebase';setTooltip(this.preference, t('branch.rebase.help'));
  this.checkbox.type='checkbox';this.checkbox.setAttribute('aria-label',t('branch.rebase'));this.checkbox.dataset.action='branch-rebase';
  this.preference.append(this.checkbox,document.createTextNode(t('branch.rebase')));
  this.checkbox.onchange=()=>void this.savePreference();
  this.status.className='branch-progress';this.status.setAttribute('role','status');
  this.openButton.type=this.cancelButton.type='button';this.openButton.className=this.cancelButton.className='quiet';
  this.openButton.textContent=t('branch.codex.open');
  this.openButton.onclick=()=>void this.openConflict();
  this.cancelButton.onclick=()=>this.cancelCurrent();
  this.backup.className='branch-backup';this.detail.className='muted';
  this.releaseHost.className='branch-worktree-release';
  this.releaseButton.type=this.archiveButton.type='button';this.releaseButton.className=this.archiveButton.className='quiet';
  this.releaseButton.onclick=()=>void this.openRelease();
  this.archiveButton.onclick=()=>void this.archive();
  this.releaseHost.append(this.releaseBranch,this.releasePath,this.releaseMessage,this.releaseButton,this.archiveButton,this.archiveHelp);
  this.status.append(this.text,this.openButton,this.cancelButton,this.detail,this.backup,this.releaseHost);
  this.confirmation.className='build-popover branch-release-confirmation';this.confirmation.setAttribute('popover','auto');
  this.confirmation.setAttribute('role','dialog');this.confirmation.setAttribute('aria-label',t('branch.release.action'));
  const title=document.createElement('h3');title.textContent=t('branch.release.action');
  const checked=document.createElement('p');checked.textContent=t('branch.release.checked');
  const unknown=document.createElement('p');unknown.textContent=t('branch.release.externalUnknown');
  const label=document.createElement('label');this.acknowledge.type='checkbox';label.append(this.acknowledge,document.createTextNode(t('branch.release.acknowledge')));
  this.acknowledge.onchange=()=>{this.confirmButton.disabled=!this.acknowledge.checked||this.submitting;};
  const close=document.createElement('button');close.type='button';close.textContent=t('branch.release.dismiss');close.onclick=()=>this.confirmation.hidePopover();
  this.confirmButton.type='button';this.confirmButton.textContent=t('branch.release.action');this.confirmButton.className='primary';this.confirmButton.onclick=()=>void this.confirmRelease();
  this.confirmation.append(title,this.confirmPath,checked,unknown,label,this.confirmError,close,this.confirmButton);document.body.append(this.confirmation);
  this.confirmation.addEventListener('toggle',event=>{if((event as ToggleEvent).newState==='closed'&&!this.releaseButton.hidden)this.releaseButton.focus();});
 }
 update(state:BranchState,busy=false){
  this.state=state;this.checkbox.checked=!!state.branchRebase;this.checkbox.disabled=!state.context||!!state.checkoutLocked||busy||this.saving;
  const op=state.branchSwitch;
  clearTimeout(this.successTimer);
  const remaining=op?.completedAt==null?0:op.completedAt+5000-Date.now();
  this.status.hidden=!op||op.phase==='succeeded'&&remaining<=0&&!op.worktreeRelease;
  if(op?.phase==='succeeded'&&remaining>0&&!op.worktreeRelease)this.successTimer=setTimeout(()=>{this.status.hidden=true;},remaining);
  if(!op){this.releaseHost.hidden=true;this.confirmation.hidePopover();this.confirmationToken='';return;}
  this.status.dataset.phase=op.phase;this.text.textContent=this.dependencies.t('branch.phase.'+op.phase);
  this.detail.textContent=[op.phase==='awaitingAgent'?this.dependencies.t('branch.delivery.'+op.delivery):'',op.error].filter(Boolean).join(' · ');
  this.detail.hidden=!this.detail.textContent;
  const canOpenConflict=['awaitingAgent','rebaseConflict'].includes(op.phase)&&!['reserved','sent','unknown'].includes(op.delivery);
  this.openButton.hidden=!op.ownerThreadID&&!canOpenConflict;
  this.openButton.disabled=this.openingConflict||busy;
  this.openButton.textContent=this.dependencies.t(op.ownerThreadID?'branch.codex.open':'branch.codex.resolve');
  this.cancelButton.hidden=(!op.holdsCheckout&&!['awaitingWorktreeRelease','rebaseConflict'].includes(op.phase))||!!op.ownerThreadID&&op.phase!=='needsReview';
  this.cancelButton.disabled=busy||this.openingConflict;this.cancelButton.textContent=this.dependencies.t(op.phase==='needsReview'?'branch.review.acknowledge':'branch.picker.cancel');
  const savedStash=op.stashSHA?op.stashName:null;
  this.backup.hidden=!op.stashSHA&&!op.rebaseBackupRef;
  this.backup.textContent=[
   savedStash?this.dependencies.t('branch.stash.backup')+' '+op.sourceBranch:'',
   op.rebaseBackupRef?this.dependencies.t('branch.rebase.backup'):'',
  ].filter(Boolean).join(' · ');
  setTooltip(this.backup,[savedStash,op.rebaseBackupRef].filter(Boolean).join('\n'));
  this.updateRelease(op,busy);
 }

 cancelCurrent(){
  const op=this.state.branchSwitch;
  if(op&&!this.cancelButton.disabled&&!this.cancelButton.hidden)
   void this.dependencies.tool('panel_cancel_branch_switch',{operationID:op.id}).then(this.dependencies.refresh).catch(this.dependencies.error);
 }

 private updateRelease(op:BranchOperation,busy:boolean){
  const release=op.worktreeRelease,t=this.dependencies.t;this.releaseHost.hidden=!release;
  if(!release){this.confirmation.hidePopover();return;}
  if(this.confirmationToken&&this.confirmationToken!==release.token){this.confirmation.hidePopover();this.acknowledge.checked=false;}
  if(op.phase!=='awaitingWorktreeRelease')this.confirmation.hidePopover();
  this.releaseBranch.textContent=release.branch;this.releasePath.textContent=release.path;
  this.releaseMessage.textContent=release.released?t(release.archived?'branch.release.archived':'branch.release.done'):release.blockers.map(t).join(' ');
  this.releaseButton.hidden=!!release.released||!['awaitingWorktreeRelease','failed'].includes(op.phase);
  this.releaseButton.textContent=t(op.phase==='awaitingWorktreeRelease'&&!release.blockers.length?'branch.release.action':'branch.release.checkAgain');
  this.releaseButton.disabled=busy||this.submitting||!!this.state.checkoutLocked;
  this.archiveButton.hidden=op.phase!=='succeeded'||!release.released||!!release.archived||!release.mimicOwned&&!release.archiveThreadID;
  this.archiveButton.disabled=busy||this.submitting||!!this.state.checkoutLocked;
  this.archiveButton.textContent=t(release.mimicOwned?'branch.release.archive':'branch.release.archiveChat');
  this.archiveHelp.hidden=this.archiveButton.hidden||!!release.mimicOwned;this.archiveHelp.textContent=t('branch.release.archiveHelp');
 }

 private async openRelease(){
  const op=this.state.branchSwitch,release=op?.worktreeRelease;if(!op||!release||this.submitting)return;
  if(op.phase!=='awaitingWorktreeRelease'||release.blockers.length){
   this.submitting=true;this.releaseButton.disabled=true;
   try{await this.dependencies.tool('panel_switch_branch',{branch:op.selectionID??op.targetBranch,context:this.state.context,requestID:crypto.randomUUID()});await this.dependencies.refresh();}
   catch(error){this.dependencies.error(error);}finally{this.submitting=false;this.update(this.state);}return;
  }
  this.confirmationToken=release.token;this.confirmPath.textContent=release.branch+'\n'+release.path;
  this.confirmError.textContent='';this.acknowledge.checked=false;this.confirmButton.disabled=true;
  this.confirmation.showPopover();this.acknowledge.focus();
 }

 private async confirmRelease(){
  const op=this.state.branchSwitch,release=op?.worktreeRelease;
  if(!op||!release||release.token!==this.confirmationToken||!this.acknowledge.checked||this.submitting)return;
  this.submitting=true;this.confirmButton.disabled=true;
  try{await this.dependencies.tool('panel_release_branch',{operationID:op.id,token:release.token,confirmed:true});this.confirmation.hidePopover();await this.dependencies.refresh();}
  catch(error){this.confirmError.textContent=String(error);this.dependencies.error(error);}
  finally{this.submitting=false;this.confirmButton.disabled=!this.acknowledge.checked;this.update(this.state);}
 }

 private async archive(){
  const op=this.state.branchSwitch,release=op?.worktreeRelease;if(!op||!release||this.submitting)return;
  if(!release.mimicOwned){if(release.archiveThreadID)await this.dependencies.open('codex://threads/'+encodeURIComponent(release.archiveThreadID)).catch(this.dependencies.error);return;}
  this.submitting=true;this.archiveButton.disabled=true;
  try{await this.dependencies.tool('panel_archive_branch_worktree',{operationID:op.id});await this.dependencies.refresh();}
  catch(error){this.dependencies.error(error);}finally{this.submitting=false;this.update(this.state);}
 }
 private async savePreference(){
  if(this.saving)return;
  this.saving=true;const enabled=this.checkbox.checked;this.checkbox.disabled=true;
  try{await this.dependencies.tool('panel_branch_preferences',{context:this.state.context,enabled});await this.dependencies.refresh();}
  catch(error){this.dependencies.error(error);}
  finally{this.saving=false;this.update(this.state);}
 }
 private async openConflict(){
  const op=this.state.branchSwitch;
  if(!op||this.openButton.disabled||this.openButton.hidden)return;
  if(op.ownerThreadID){
   await this.dependencies.open('codex://threads/'+encodeURIComponent(op.ownerThreadID)).catch(this.dependencies.error);
   return;
  }
  this.openingConflict=true;this.openButton.disabled=true;
  try{
   await this.dependencies.tool('panel_open_branch_conflict',{operationID:op.id});
   await this.dependencies.refresh();
  }catch(error){this.dependencies.error(error);}
  finally{this.openingConflict=false;this.update(this.state);}
 }
}
