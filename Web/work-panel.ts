// Created by Василий Маслов on 13.10.2026.
import {ToolFailure} from './panel-transport';
import {setTooltip} from './ui-kit';
type WorkDocument={id:string;title:string;url:string;version?:number;content?:string;nextOffset?:number;incomplete?:boolean};
type WorkIssue={key:string;title:string;status:string;url:string;description:string;requirements:Record<string,string>;documents:WorkDocument[];incomplete:boolean};
export type WorkSnapshot={presetID?:string;phase:string;candidates:string[];issue?:WorkIssue;fetchedAt?:string;stale:boolean;error?:string;manual:boolean;connecting?:boolean;message?:string;presets?:{id:string;title:string}[]};
type Evidence={id:string;title:string;result:string};
type Context={checkoutId:string;branch:string;profileRevision:string|null};
type SearchPage={issues?:WorkIssue[];documents?:WorkDocument[];nextCursor?:string};
type WorkSheet={
 dialog:HTMLDialogElement; title:HTMLElement; body:HTMLElement; feedback:HTMLElement; footer:HTMLElement;
 pending:boolean;
};
let nextTitleID=0;
const node=<K extends keyof HTMLElementTagNameMap>(tag:K,text='',className='')=>{const n=document.createElement(tag);n.textContent=text;n.className=className;return n;};

/** B23/02 keeps the tile fixed; polling preserves open drafts and rejects previous-branch responses. */
export class WorkPanel {
 readonly host=node('div','','work-panel');
 private snapshot:WorkSnapshot={phase:'unconfigured',candidates:[],stale:false,manual:false};
 private identity='';private generation=0;private full=true;private sheet:WorkSheet|null=null;
 private returnFocus:HTMLElement|null=null;private compactNotice='';private context:Context|null=null;
 private connectionControls:{sheet:WorkSheet;connect:HTMLButtonElement;disconnect:HTMLButtonElement;message:HTMLElement}|null=null;
 private copyAction:HTMLButtonElement;private documentsAction:HTMLButtonElement;private connectionAction:HTMLButtonElement;
 private dismissPopup:(()=>void)|null=null;
 private heading=node('div','','work-header');private selector:HTMLButtonElement;
 private title=node('button','','work-title');private status=node('p','','work-status');private actions=node('div','','work-actions');
 constructor(private call:<T=any>(name:string,args?:Record<string,unknown>)=>Promise<T>,private t:(key:string)=>string,private open:(url:string)=>Promise<void>,private send:(text:string)=>Promise<void>){
  this.selector=this.button(t('work.choose'),()=>this.actionsMenu());this.heading.append(this.selector,this.status);
  this.status.setAttribute('role','status');
  this.title.type='button';this.title.onclick=()=>this.criteria();
  // Retain compact controls: polling must not detach the keyboard target.
  this.copyAction=this.button('',()=>{const issue=this.snapshot.issue;if(issue)void this.copy(this.contextText(issue));},'primary');
  this.documentsAction=this.button('',()=>this.documents());
  this.connectionAction=this.button('',()=>['choose','empty'].includes(this.snapshot.phase)?this.search():this.connection(),'primary');
  this.actions.append(this.copyAction,this.documentsAction,this.connectionAction);this.host.append(this.heading,this.title,this.actions);
 }
 update(parent:HTMLElement,full:boolean,snapshot:WorkSnapshot|undefined,context:Context|null){
  const identity=JSON.stringify([context?.checkoutId,context?.branch,context?.profileRevision,snapshot?.presetID,snapshot?.issue?.key]);if(identity!==this.identity){this.identity=identity;this.generation++;this.compactNotice='';if(!this.connectionControls||JSON.stringify(this.context)!==JSON.stringify(context)||this.snapshot.presetID!==snapshot?.presetID)this.closePopup(false);}
  this.snapshot=snapshot??{phase:'unconfigured',candidates:[],stale:false,manual:false};this.full=full;this.context=context;if(this.host.parentElement!==parent)parent.append(this.host);parent.classList.add('work-summary');this.host.classList.toggle('work-mini',!full);
  const issue=this.snapshot.issue;this.selector.textContent=(issue?.key??this.t('work.choose'))+' ⌄';this.title.textContent=issue?.title??this.t('work.phase.'+this.snapshot.phase);this.title.disabled=!issue;
  const error=this.snapshot.error;
  this.status.textContent=this.compactNotice||(this.snapshot.stale?this.t('work.stale'):error?this.t('work.error.'+error):this.snapshot.phase==='loading'?this.t('work.phase.loading'):this.snapshot.message||issue?.status||'');
  setTooltip(this.status, [error?this.t('work.error.'+error):'',this.status.textContent,this.snapshot.fetchedAt?new Date(this.snapshot.fetchedAt).toLocaleString():'',issue?.incomplete?this.t('work.incomplete'):''].filter(Boolean).join(' · '));
  setTooltip(this.title, issue?.title??this.title.textContent??'');
  this.copyAction.hidden=this.documentsAction.hidden=!issue;
  this.connectionAction.hidden=!!issue||this.snapshot.phase==='loading';
  this.copyAction.textContent=this.t(full?'work.context.copy':'work.context');
  this.documentsAction.textContent=this.t('work.documents')+(full?' · '+(issue?.documents.length??0):'');
  this.connectionAction.textContent=this.t(['choose','empty'].includes(this.snapshot.phase)?'work.choose':'work.connect');
  this.updateConnection();
 }

 // Secondary commands and their presentation own feedback and in-flight reads.
 private actionsMenu(){
  const sheet=this.popup(this.t('work.popup.actions'),this.selector),issue=this.snapshot.issue;
  const {body}=sheet;
  if(issue)body.append(
   this.button(this.t('work.openJira'),()=>this.perform(sheet,()=>this.open(issue.url))),
   this.button(this.t('work.criteria')+(Object.keys(issue.requirements).length?' · '+Object.keys(issue.requirements).length:''),()=>this.criteria()),
   this.button(this.t('work.report'),()=>this.report())
  );
  body.append(this.button(this.t('work.choose'),()=>this.search()));
  for(const key of this.snapshot.candidates)body.append(this.button(key,()=>this.select(sheet,key)));
  body.append(this.button(this.t('work.search.confluence'),()=>this.search('confluence')));
  const refresh=this.button(this.t('refresh'),()=>this.refresh(sheet,true));
  refresh.disabled=this.snapshot.phase==='loading';
  body.append(refresh,this.button(this.t('work.connect'),()=>this.connection()));
  if(this.snapshot.error)this.feedback(sheet,this.t('work.error.'+this.snapshot.error),true);
 }

 private button(label:string,action:()=>void,tone='quiet'){
  const button=node('button',label,'work-button '+tone);
  button.type='button';
  button.onclick=action;
  return button;
 }

 private closePopup(restoreFocus=true){
  const active=document.activeElement,old=this.sheet,trigger=this.returnFocus;
  const ownsFocus=active===document.body||!!old?.dialog.contains(active)||active===trigger;
  this.dismissPopup?.();
  this.dismissPopup=null;
  this.sheet=null;
  this.returnFocus=null;
  this.connectionControls=null;
  old?.dialog.close();
  old?.dialog.remove();
  if(restoreFocus&&ownsFocus&&trigger?.isConnected)trigger.focus({preventScroll:true});
 }

 /** Compact lists stay anchored. Every window has one scrolling body. */
 private popup(label:string,anchor?:HTMLElement){
  const trigger=this.returnFocus??anchor??(document.activeElement instanceof HTMLElement?document.activeElement:null);
  this.closePopup(false);
  this.returnFocus=trigger;
  const dialog=node('dialog','','work-dialog');
  const header=node('div','','work-header'),title=node('strong',label);
  const body=node('div','','work-dialog-body'),footer=node('div','','work-dialog-footer');
  const feedback=node('p','','work-feedback');
  feedback.setAttribute('role','status');
  feedback.hidden=true;
  title.id='work-dialog-title-'+(++nextTitleID);
  dialog.setAttribute('aria-labelledby',title.id);
  header.append(title,this.button(this.t('work.close'),()=>this.closePopup()));
  dialog.append(header,body,footer);
  body.append(feedback);
  document.body.append(dialog);
  const sheet:WorkSheet={dialog,title,body,feedback,footer,pending:false};
  this.sheet=sheet;
  dialog.addEventListener('close',()=>{if(this.sheet===sheet)this.closePopup();});
  if(anchor){
   dialog.classList.add('work-popover');
   dialog.show();
   const position=()=>{
    const a=anchor.getBoundingClientRect(),r=dialog.getBoundingClientRect();
    dialog.style.left=Math.max(16,Math.min(a.left,innerWidth-r.width-16))+'px';
    dialog.style.top=Math.max(16,Math.min(innerHeight-r.height-16,a.bottom+8+r.height<=innerHeight-16?a.bottom+8:a.top-r.height-8))+'px';
   };
   const observer=new ResizeObserver(position);
   observer.observe(dialog);
   position();
   const outside=(e:PointerEvent)=>{
    if(!dialog.contains(e.target as Node)&&!anchor.contains(e.target as Node))this.closePopup(false);
   };
   const escape=(e:KeyboardEvent)=>{
    if(e.key!=='Escape'||!this.current(sheet))return;
    e.preventDefault();
    e.stopPropagation();
    this.closePopup();
   };
   document.addEventListener('pointerdown',outside,true);
   document.addEventListener('keydown',escape,true);
   window.addEventListener('resize',position);
   window.addEventListener('scroll',position,true);
   this.dismissPopup=()=>{
    observer.disconnect();
    document.removeEventListener('pointerdown',outside,true);
    document.removeEventListener('keydown',escape,true);
    window.removeEventListener('resize',position);
    window.removeEventListener('scroll',position,true);
   };
  }else{
   dialog.showModal();
   dialog.addEventListener('cancel',e=>{e.preventDefault();this.closePopup();});
   dialog.addEventListener('click',e=>{if(e.target===dialog)this.closePopup();});
  }
  return sheet;
 }

 private current(sheet:WorkSheet){return this.sheet===sheet&&sheet.dialog.open;}

 private feedback(sheet:WorkSheet,message='',error=false){
  sheet.feedback.textContent=message;
  sheet.feedback.hidden=!message;
  sheet.feedback.classList.toggle('failed',error);
 }

 private errorText(error:unknown){
  const key='work.error.'+(error instanceof ToolFailure?error.code:'network');
  const label=this.t(key);
  return label===key?this.t('work.error.network'):label;
 }

 private async perform(sheet:WorkSheet,action:()=>Promise<void>,failure?:string){
  if(!this.current(sheet)||sheet.pending)return;
  sheet.pending=true;
  this.feedback(sheet);
  try{await action();}
  catch(error){if(this.current(sheet))this.feedback(sheet,[failure,this.errorText(error)].filter(Boolean).join(' '),true);}
  finally{sheet.pending=false;}
 }

 private refresh(sheet:WorkSheet,force=false){
  return this.perform(sheet,async()=>{
   const result=await this.call<WorkSnapshot>('panel_work_context',force?{refresh:true}:{});
   if(!this.current(sheet)||!this.host.parentElement)return;
   this.update(this.host.parentElement,this.full,result,this.context);
   if(result.error&&this.current(sheet))this.feedback(sheet,this.t('work.error.'+result.error),true);
  });
 }

 private select(sheet:WorkSheet,issue:string){
  return this.perform(sheet,async()=>{
   const result=await this.call<WorkSnapshot>('panel_work_select',{issue});
   if(!this.current(sheet)||!this.host.parentElement)return;
   if(result.error){this.feedback(sheet,this.t('work.error.'+result.error),true);return;}
   this.closePopup();
   this.update(this.host.parentElement,this.full,result,this.context);
  });
 }

 private search(initialService='jira'){
  const title=(service:string)=>this.t(service==='jira'?'work.popup.search':'work.search.confluence');
  const sheet=this.popup(title(initialService)),input=node('input'),service=node('select');
  const form=node('form','','work-search-form'),results=node('div','','work-search-results');
  input.placeholder=this.t('work.search.placeholder');
  input.setAttribute('aria-label',input.placeholder);
  service.setAttribute('aria-label',this.t('work.search.service'));
  service.append(new Option('Jira','jira'),new Option('Confluence','confluence'));
  service.value=initialService;
  const submit=node('button',this.t('work.search'),'work-button primary');
  submit.type='submit';
  const more=this.button(this.t('work.more'),()=>void run(true),'secondary');
  more.hidden=true;
  const seen=new Set<string>();
  const cursors=new Set<string>();
  let cursor:string|undefined,revision=0;
  const reset=()=>{
   revision++;
   seen.clear();
   cursors.clear();
   cursor=undefined;
   results.replaceChildren();
   more.hidden=true;
   this.feedback(sheet);
  };
  const run=async(append=false)=>{
   const query=input.value.trim();
   if(!query||sheet.pending)return;
   if(!append)reset();
   const requested=revision,requestedService=service.value,requestedCursor=append?cursor:undefined;
   submit.disabled=more.disabled=true;
   try{
    await this.perform(sheet,async()=>{
     this.feedback(sheet,this.t('work.loading'));
     let response:SearchPage;
     try{
      response=await this.call<SearchPage>('panel_work_search',{query,service:requestedService,...(requestedCursor?{cursor:requestedCursor}:{})});
     }catch(error){
      if(revision===requested&&this.current(sheet))this.feedback(sheet,[append?this.t('work.search.moreFailed'):'',this.errorText(error)].filter(Boolean).join(' '),true);
      return;
     }
     if(!this.current(sheet)||requested!==revision)return;
     this.feedback(sheet);
     if(requestedCursor)cursors.add(requestedCursor);
     for(const issue of response.issues??[]){
      if(seen.has(issue.key))continue;
      seen.add(issue.key);
      results.append(this.button(issue.key+' · '+issue.title,()=>this.select(sheet,issue.key)));
     }
     for(const page of response.documents??[]){
      if(seen.has(page.id))continue;
      seen.add(page.id);
      results.append(this.button(page.title,()=>this.read(page)));
     }
     cursor=response.nextCursor&&!cursors.has(response.nextCursor)?response.nextCursor:undefined;
     if(!results.children.length&&!cursor)this.feedback(sheet,this.t('work.search.empty'));
     if(!cursor&&document.activeElement===more)(results.querySelector<HTMLButtonElement>('button:last-child')??submit).focus({preventScroll:true});
     more.hidden=!cursor;
    });
   }finally{submit.disabled=more.disabled=false;}
  };
  input.addEventListener('input',reset);
  service.addEventListener('change',()=>{sheet.title.textContent=title(service.value);reset();});
  form.onsubmit=e=>{e.preventDefault();void run();};
  form.append(input,service,submit);
  sheet.body.append(form,results,sheet.feedback,more,this.button(this.t('work.connect'),()=>this.connection()));
  input.focus();
 }

 private documents(){
  const sheet=this.popup(this.t('work.documents'),this.documentsAction),pages=this.snapshot.issue?.documents??[];
  if(!pages.length)sheet.body.append(node('p',this.t('work.documents.empty'),'work-status'));
  for(const page of pages){
   const row=node('div','','work-document-row');
   const copy=this.button('⧉',()=>void this.copy(page.url,'work.link.copied',sheet));
   setTooltip(copy,this.t('work.link.copy'));
   copy.setAttribute('aria-label',this.t('work.link.copy')+' · '+page.title);
   row.append(this.button(page.title+' ↗',()=>this.perform(sheet,()=>this.open(page.url))),copy);
   sheet.body.append(row);
  }
  sheet.body.append(sheet.feedback);
  if(pages.length)sheet.body.append(this.button(this.t('work.readHere'),()=>this.reader()));
  sheet.body.append(this.button(this.t('work.search.confluence'),()=>this.search('confluence')));
 }

 private reader(){
  const sheet=this.popup(this.t('work.popup.reader'),this.documentsAction);
  for(const page of this.snapshot.issue?.documents??[])sheet.body.append(this.button(page.title,()=>this.read(page)));
 }

 private read(page:WorkDocument){
  const sheet=this.popup(page.title);
  const article=node('pre','','work-document');
  const status=node('p','','work-status');
  let offset:number|undefined=0;
  let original=page.url,version=page.version;
  const more=this.button(this.t('work.retry'),()=>void load(),'secondary');
  const open=this.button(this.t('work.openOriginal'),()=>this.perform(sheet,()=>this.open(original)),'secondary');
  const load=async()=>{
   const requested=offset;
   if(requested===undefined||sheet.pending)return;
   more.disabled=true;
   await this.perform(sheet,async()=>{
    this.feedback(sheet,this.t('work.loading'));
    const result=await this.call<WorkDocument>('panel_work_page',{page:page.id,offset:requested});
    if(!this.current(sheet))return;
    if(requested>0&&version!=null&&result.version!=null&&version!==result.version)
     throw new ToolFailure('','staleContext');
    version=result.version??version;
    this.feedback(sheet);
    sheet.title.textContent=result.title;
    original=result.url;
    article.append(document.createTextNode(result.content??''));
    offset=typeof result.nextOffset==='number'&&result.nextOffset>requested?result.nextOffset:undefined;
    status.textContent=result.incomplete?this.t('work.incomplete'):'';
    status.hidden=!status.textContent;
    if(offset===undefined&&document.activeElement===more)open.focus({preventScroll:true});
    more.textContent=this.t('work.more');
    more.hidden=offset===undefined;
   },this.t(requested===0?'work.reader.failed':'work.reader.moreFailed'));
   more.disabled=false;
  };
  status.hidden=true;
  sheet.dialog.classList.add('work-reading');
  sheet.body.append(article);
  sheet.footer.append(status,sheet.feedback,more,open);
  void load();
 }

 private criteria(){
  const issue=this.snapshot.issue;
  if(!issue)return;
  const sheet=this.popup(this.t('work.criteria'),this.title);
  if(issue.description)sheet.body.append(node('pre',issue.description,'work-document'));
  for(const [key,value]of Object.entries(issue.requirements??{}))sheet.body.append(node('strong',key),node('pre',value,'work-document'));
 }

 private connection(){
  const sheet=this.popup(this.t('work.popup.connection'));
  const presets=this.snapshot.presets??[];
  if(!presets.length)sheet.body.append(node('p',this.t('work.unconfigured')));
  for(const preset of presets){
   sheet.body.append(this.button(preset.title+(preset.id===this.snapshot.presetID?' ✓':''),()=>this.perform(sheet,async()=>{
    await this.call('panel_work_connect',{operation:'choose',presetID:preset.id});
    if(!this.current(sheet))return;
    const result=await this.call<WorkSnapshot>('panel_work_context');
    if(!this.current(sheet)||!this.host.parentElement)return;
    this.closePopup();
    this.update(this.host.parentElement,this.full,result,this.context);
   }),'secondary'));
  }
  const connect=this.button(this.t('work.connect'),()=>this.perform(sheet,async()=>{
   await this.call('panel_work_connect',{operation:'connect'});
   if(this.current(sheet))this.feedback(sheet,this.t('work.login.instructions'));
  }),'primary');
  const disconnect=this.button(this.t('work.disconnect'),()=>this.perform(sheet,async()=>{
   await this.call('panel_work_connect',{operation:'disconnect'});
   if(!this.current(sheet))return;
   const result=await this.call<WorkSnapshot>('panel_work_context');
   if(this.current(sheet)&&this.host.parentElement)this.update(this.host.parentElement,this.full,result,this.context);
  }),'secondary');
  const message=node('p','','work-status');
  message.setAttribute('role','status');
  sheet.body.append(message);
  sheet.footer.append(sheet.feedback,connect,disconnect);
  this.connectionControls={sheet,connect,disconnect,message};
  this.updateConnection();
 }

 private updateConnection(){
  const controls=this.connectionControls;
  if(!controls)return;
  controls.connect.disabled=controls.disconnect.disabled=!this.snapshot.presets?.length||!!this.snapshot.connecting;
  controls.message.textContent=this.snapshot.connecting?this.t('work.loading'):this.snapshot.message??'';
  controls.message.hidden=!controls.message.textContent;
  if(this.snapshot.message&&!this.snapshot.connecting&&controls.sheet.feedback.textContent===this.t('work.login.instructions'))this.feedback(controls.sheet);
 }

 private report(){
  const sheet=this.popup(this.t('work.report')),selected=new Set<string>(),editor=node('textarea');
  const evidenceList=node('div','','work-report-evidence');
  editor.rows=8;
  editor.setAttribute('aria-label',this.t('work.report'));
  const prepare=this.button(this.t('work.report.prepare'),()=>void generate(false),'secondary');
  const copy=this.button(this.t('work.copy'),()=>void this.copy(editor.value,'work.report.copied',sheet),'secondary');
  const agent=this.button(this.t('work.agent.extend'),()=>this.perform(sheet,()=>this.send(this.t('work.agent.prompt')+'\n\n'+editor.value)),'secondary');
  const syncActions=()=>{copy.disabled=agent.disabled=!editor.value.trim();};
  const generate=async(initial:boolean)=>{
   if(sheet.pending)return;
   const previous=editor.value;
   prepare.disabled=true;
   await this.perform(sheet,async()=>{
    this.feedback(sheet,this.t('work.loading'));
    const next=await this.call<{text:string;evidence?:Evidence[]}>('panel_work_report',{evidenceIDs:[...selected]});
    if(!this.current(sheet))return;
    this.feedback(sheet);
    if(editor.value===previous)editor.value=next.text;
    if(initial||!evidenceList.children.length){
     for(const evidence of next.evidence??[]){
      const label=node('label',evidence.title+' · '+evidence.result),check=node('input');
      check.type='checkbox';
      check.onchange=()=>{if(check.checked)selected.add(evidence.id);else selected.delete(evidence.id);};
      label.prepend(check);
      evidenceList.append(label);
     }
    }
    syncActions();
   });
   prepare.disabled=false;
  };
  editor.addEventListener('input',syncActions);
  sheet.dialog.classList.add('work-report');
  sheet.body.append(evidenceList,prepare,editor);
  sheet.footer.append(sheet.feedback,copy,agent);
  syncActions();
  void generate(true);
 }

 private contextText(issue:WorkIssue){
  return [issue.key+' · '+issue.title,issue.url,issue.status,issue.description,
   ...Object.entries(issue.requirements??{}).sort(([a],[b])=>a.localeCompare(b)).map(([key,value])=>key+': '+value),
   ...issue.documents.map(d=>d.title+': '+d.url)].join('\n\n');
 }

 private async copy(value:string,message='work.copied',sheet?:WorkSheet){
  const generation=this.generation;
  const current=()=>generation===this.generation&&(sheet?this.current(sheet):!this.sheet);
  try{
   await navigator.clipboard.writeText(value);
   if(!current())return;
   if(sheet)this.feedback(sheet,this.t(message));
   else{
    this.compactNotice=this.t(message);
    if(this.host.parentElement)this.update(this.host.parentElement,this.full,this.snapshot,this.context);
   }
  }catch{
   if(!current())return;
   const target=sheet??this.popup(this.t('work.copy')),area=node('textarea');
   target.body.querySelector('.work-manual-copy')?.remove();
   const manual=node('div','','work-manual-copy');
   area.value=value;
   area.rows=3;
   area.readOnly=true;
   area.setAttribute('aria-label',this.t('work.copy'));
   manual.append(node('p',this.t('work.copy.manual')),area);
   target.body.append(manual);
   this.feedback(target);
   area.focus();
   area.select();
  }
 }
}
