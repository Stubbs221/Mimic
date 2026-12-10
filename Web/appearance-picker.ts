// Created by Василий Маслов on 12.10.2026.
import {appearances,type AppearanceSnapshot,type CodexAppearance} from './appearance';

/** Inert previews and a local save state are independent of task admission and project binding. */
export class AppearancePicker {
 readonly host=document.createElement('section');
 private options=new Map<CodexAppearance,HTMLButtonElement>();
 private message=document.createElement('p');
 private saving=false;
 private failure='';
 private snapshot:AppearanceSnapshot|null=null;
 constructor(private t:(key:string)=>string,private save:(value:CodexAppearance,revision:number)=>Promise<AppearanceSnapshot>,private supported:(value:CodexAppearance)=>Promise<boolean>){
  this.host.className='appearance-picker';this.host.setAttribute('role','radiogroup');this.host.setAttribute('aria-label',t('setup.appearance'));
  const choices=document.createElement('div');
  choices.className='appearance-choices';
  for(const value of appearances){
   const button=document.createElement('button');button.type='button';button.className='appearance-choice';button.dataset.appearanceChoice=value;button.setAttribute('role','radio');
   const preview=document.createElement('span');
   preview.className='appearance-miniature';
   preview.dataset.previewAppearance=value;
   preview.setAttribute('aria-hidden','true');
   const brand=document.createElement('span');
   brand.className='appearance-miniature-brand';
   brand.textContent='Mimic · DemoApp';
   preview.append(brand);
   for(let index=0;index<3;index++){
    const tile=document.createElement('span');
    tile.className='appearance-miniature-tile';
    preview.append(tile);
   }
   const title=document.createElement('span');
   title.className='appearance-choice-title';
   title.textContent=t('appearance.'+value);
   button.append(preview,title);
   button.onclick=()=>void this.choose(value);
   button.onkeydown=event=>{if(this.saving)return;if(!['ArrowLeft','ArrowRight','ArrowUp','ArrowDown','Home','End'].includes(event.key))return;event.preventDefault();const index=appearances.indexOf(value),next=event.key==='Home'?0:event.key==='End'?appearances.length-1:(index+(['ArrowLeft','ArrowUp'].includes(event.key)?-1:1)+appearances.length)%appearances.length;this.options.get(appearances[next])!.focus();void this.choose(appearances[next]);};
   this.options.set(value,button);choices.append(button);
  }
  this.message.id='mimic-appearance-message';this.message.className='appearance-message';this.message.setAttribute('role','status');
  this.host.append(choices,this.message);
 }
 update(snapshot:AppearanceSnapshot|null){
  this.snapshot=snapshot;
  for(const [value,button]of this.options){
   const selected=snapshot?.selection===value;
   button.setAttribute('aria-checked',String(selected));
   button.setAttribute('aria-disabled',String(this.saving||!snapshot));
   button.tabIndex=selected||!snapshot&&value==='tileGrid'?0:-1;
   button.disabled=!snapshot;
  }
  this.host.setAttribute('aria-busy',String(this.saving));
  this.message.textContent=this.saving?this.t('appearance.saving')
   :!snapshot?this.t('appearance.updateRequired')
   :this.failure||(snapshot.persistenceFailed?this.t('appearance.recovery'):'');
  this.message.hidden=!this.message.textContent;
  if(this.message.hidden)this.host.removeAttribute('aria-describedby');
  else this.host.setAttribute('aria-describedby',this.message.id);
  this.message.classList.toggle('failed',!this.saving&&!!(this.failure||snapshot?.persistenceFailed));
 }
 private async choose(value:CodexAppearance){
  if(this.saving||!this.snapshot)return;
  if(this.snapshot.selection===value&&!this.failure&&!this.snapshot.persistenceFailed)return;
  const revision=this.snapshot.revision,focused=document.activeElement as HTMLElement;
  this.saving=true;this.failure='';this.update(this.snapshot);
  try{
   if(!await this.supported(value))throw new Error(this.t('appearance.fontMissing'));
   this.snapshot=await this.save(value,revision);
  }catch(error){this.failure=error instanceof Error?error.message:this.t('appearance.saveFailed');}
  finally{this.saving=false;this.update(this.snapshot);if(focused?.isConnected&&this.host.getClientRects().length&&document.activeElement===document.body)focused.focus({preventScroll:true});}
 }
}
