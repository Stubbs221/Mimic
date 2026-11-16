// Created by Василий Маслов on 27.10.2026.
import {setTooltip} from './ui-kit';
import {afterRetroPointerRelease} from './retro-interactions';
type Translate=(key:string)=>string;
type Tool=(name:string,args:Record<string,unknown>)=>Promise<any>;
let pickerID=0;

/** Remote search and launch selection are separate; late replies never select another query. */
export function remoteBranchPicker(host:HTMLElement,initial:string,tool:Tool,t:Translate,select:(branch:string)=>void,unavailable:(message:string)=>void){
 const trigger=document.createElement('button');trigger.type='button';trigger.className='ci-branch-trigger';
 const popup=document.createElement('div');popup.className='ci-branch-popover';popup.popover='auto';popup.id='ci-branch-'+(++pickerID);popup.setAttribute('role','dialog');popup.setAttribute('aria-label',t('ci.launch.branch'));
 const search=document.createElement('input');search.type='search';search.placeholder=t('ci.launch.search');search.setAttribute('aria-label',t('ci.launch.search'));
 const message=document.createElement('p'),list=document.createElement('div'),retry=document.createElement('button');
 message.setAttribute('role','status');retry.type='button';retry.textContent=t('ci.feed.retry');retry.hidden=true;
 list.className='ci-branch-results';popup.append(search,message,retry,list);host.append(trigger,popup);
 trigger.setAttribute('aria-controls',popup.id);trigger.setAttribute('aria-expanded','false');
 let chosen='',revision=0,timer:ReturnType<typeof setTimeout>|undefined;
 const label=()=>{trigger.textContent=(chosen||t('ci.launch.branch'))+' ⌄';setTooltip(trigger, chosen);};label();
 const close=()=>{revision++;clearTimeout(timer);popup.hidePopover();trigger.focus({preventScroll:true});};
 const choose=(branch:string)=>{chosen=branch;label();select(branch);unavailable('');close();};
 async function load(query:string,restore=false){
  const current=++revision;retry.hidden=true;message.textContent=t('ci.loading');list.replaceChildren();
  try{
   const result=await tool('list_remote_branches',{query});if(current!==revision)return;
   const branches=(result.branches as unknown[]).filter((value):value is string=>typeof value==='string');
   if(restore&&initial&&branches.includes(initial)){chosen=initial;label();select(initial);}
   unavailable('');
   message.textContent=branches.length?'':t('ci.launch.noBranches');
   for(const branch of branches){const row=document.createElement('button');row.type='button';row.className='ci-branch-option';row.textContent=branch;setTooltip(row, branch);row.setAttribute('aria-pressed',String(branch===chosen));row.onclick=()=>choose(branch);row.onkeydown=event=>{if(!['ArrowDown','ArrowUp','Home','End'].includes(event.key))return;event.preventDefault();const rows=Array.from(list.querySelectorAll('button')),index=rows.indexOf(row);rows[event.key==='Home'?0:event.key==='End'?rows.length-1:Math.max(0,Math.min(rows.length-1,index+(event.key==='ArrowDown'?1:-1)))]?.focus();};list.append(row);}
  }catch(error){if(current===revision){
   message.textContent=error instanceof Error?error.message:t('ci.error.network');retry.hidden=false;
   if(!chosen)unavailable(message.textContent);
  }}
 }
 trigger.onclick=()=>afterRetroPointerRelease(()=>{
  if(!trigger.isConnected||trigger.disabled)return;
  if(popup.matches(':popover-open')){close();return;}
  const bounds=trigger.getBoundingClientRect();popup.style.left=Math.max(16,Math.min(bounds.left,innerWidth-376))+'px';popup.style.top=Math.max(16,Math.min(bounds.bottom+6,innerHeight-300))+'px';
  popup.showPopover();search.value='';search.focus();void load('');
 });
 retry.onclick=()=>{search.focus();void load(search.value);};
 popup.addEventListener('toggle',()=>{
  const isOpen=popup.matches(':popover-open');trigger.setAttribute('aria-expanded',String(isOpen));
  if(!isOpen){revision++;clearTimeout(timer);}
 });
 popup.onkeydown=event=>{if(event.key==='Escape'&&!event.isComposing){event.stopPropagation();event.preventDefault();close();}};
 search.oninput=()=>{
  revision++;clearTimeout(timer);list.replaceChildren();retry.hidden=true;message.textContent=t('ci.loading');
  timer=setTimeout(()=>void load(search.value),250);
 };
 search.onkeydown=event=>{if(event.key==='ArrowDown'){event.preventDefault();list.querySelector('button')?.focus();}};
 // Run after the form has registered its controls and validity callback.
 queueMicrotask(()=>{select('');void load(initial,true);});
 return trigger;
}
