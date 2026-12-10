// Created by Василий Маслов on 16.10.2026.
import {element as node,setTooltip} from './ui-kit';

export type ServiceField = {
 id:string; title:string; kind:string; required:boolean; defaultValue:string; advanced:boolean; secret:boolean;
 source?:string; choices?:{value:string;title:string}[]; customChoice?:boolean; pattern?:string;
};
type Variant = {id:string;title:string;fields:ServiceField[]};
type Action = {id:string;title:string;hint:string;usesUID:boolean;returnsUID:boolean;variants:Variant[];group?:string};
export type ServiceCatalog = {id:string;title:string;block:`profile:${string}:${string}`;actions:Action[];environmentPanelID?:string};
type Context = {namespace:string;appVersion:string;checkout?:string;profileRevision?:string;sourceRevision?:string};
type Drafts = Record<string,Record<string,string>>;
type Recent = {uid:string;contact:string};
type Configuration = {tool:ServiceCatalog;context:Context;state:{uid?:string;drafts?:Drafts;recent?:Recent[];result?:Result}};
type Result = {requestID:string;phase:string;namespace?:string;actionID?:string;variantID?:string;uid?:string;subscriptionID?:string;secretPayload?:boolean;data?:unknown};
type Recovery = {present:boolean;open:()=>void};

const secretKey = (key:string) => /password|session|token|code/i.test(key);
const validUID = (uid:string) => /^[1-9][0-9]{0,19}$/.test(uid) && BigInt(uid)<=18446744073709551615n;
const dataField = (data:unknown,key:string) => data && typeof data==='object' && !Array.isArray(data) ? (data as Record<string,unknown>)[key] : undefined;
const stringValue = (value:unknown) => typeof value==='string' || typeof value==='number' ? String(value) : '';

export function maskServiceSecrets(value:unknown):unknown {
 if (Array.isArray(value)) return value.map(maskServiceSecrets);
 if (value && typeof value==='object') {
  return Object.fromEntries(Object.entries(value).map(([key,item])=>[key,secretKey(key)?'••••••':maskServiceSecrets(item)]));
 }
 return value;
}

/** Keeps an editable, per-context form while the native owner admits and executes requests. */
export class ServiceToolPanel {
 readonly host=node('div','','service-tool');
 private config:Configuration|null=null;
 private identity='';
 private actionID='';
 private variantID='';
 private drafts:Drafts={};
 private result:Result|null=null;
 private resultWasEdited=false;
 private generation=0;
 private pending=false;
 private refreshing=false;
 private refreshAgain=false;
 private hasConfirmedEnvironment=false;
 private unconfirmedUIDEdited=false;
 private unconfirmedFields:Drafts={};
 private localError='';
 private popup:HTMLDialogElement|null=null;
 private saveTimer:ReturnType<typeof setTimeout>|undefined;
 private refreshKey='';
 private recovery:Recovery|null=null;
 private namespace=node('span','','service-namespace');
 private uid=node('input');
 private uidLabel=node('label','','service-uid');
 private recent:HTMLButtonElement;
 private action=node('select');
 private variant=node('select');
 private fields=node('div','','service-fields');
 private blocked=node('div','','service-blocked');
 private recoverButton:HTMLButtonElement;
 private status=node('span','','service-status');
 private outcome=node('div','','service-outcome');
 private outcomeStatus=node('span');
 private outcomeContext=node('span');
 private runButton:HTMLButtonElement;
 private extraButton:HTMLButtonElement;
 private resultButton:HTMLButtonElement;

 constructor(
  readonly definition:ServiceCatalog,
  private call:<T=any>(name:string,args?:Record<string,unknown>)=>Promise<T>,
  private t:(key:string)=>string,
  private toggle?:()=>void
 ) {
  const top=node('div','','service-heading');
  const title=this.button(definition.title,()=>this.toggle?.());
  title.className='service-title';
  this.recent=this.button('◷',()=>this.showRecent());
  this.recent.className='service-recent';
  setTooltip(this.recent, this.t('service.recent'));
  this.recent.setAttribute('aria-label',(this.recent.dataset.mimicTooltip ?? ''));
  top.append(title,this.namespace,this.recent);

  const selectors=node('div','','service-selectors');
  this.uidLabel.append(node('span','UID'),this.uid);
  this.uid.setAttribute('aria-label','UID');
  this.uid.inputMode='numeric';
  this.uid.autocomplete='off';
  this.uid.oninput=()=>{
   if (!this.hasConfirmedEnvironment) this.unconfirmedUIDEdited=true;
   this.scheduleSave();
  };
  this.action.setAttribute('aria-label',t('service.action'));
  this.action.append(new Option(t('service.chooseAction'),''));
  const groups=new Map<string,HTMLOptGroupElement>();
  for (const action of definition.actions) {
   const option=new Option(action.title,action.id);
   if (!action.group) { this.action.append(option); continue; }
   let group=groups.get(action.group);
   if (!group) {
    group=node('optgroup'); group.label=action.group;
    groups.set(action.group,group); this.action.append(group);
   }
   group.append(option);
  }
  this.action.onchange=()=>{
   this.actionID=this.action.value;
   this.variantID=this.currentAction()?.variants[0]?.id??'';
   this.localError='';
   this.popup?.close();
   this.buildForm();
  };
  this.variant.setAttribute('aria-label',t('service.mode'));
  this.variant.onchange=()=>{
   this.variantID=this.variant.value;
   this.localError='';
   this.buildForm();
  };
  selectors.append(this.uidLabel,this.action);

  this.recoverButton=this.button('',()=>this.recovery?.open());
  this.blocked.append(node('span',t('service.noEnvironment')),this.recoverButton);
  const actions=node('div','','service-actions');
  this.runButton=this.button(t('service.run'),()=>void this.run());
  this.runButton.className='primary service-run';
  this.extraButton=this.button(t('service.extra'),()=>this.showExtra());
  this.extraButton.className='service-extra';
  this.extraButton.setAttribute('aria-label',t('service.extra'));
  this.resultButton=this.button(t('service.result'),()=>this.showResult());
  this.resultButton.className='service-result';
  this.status.setAttribute('role','status');
  this.outcome.setAttribute('role','status');
  this.outcome.append(this.outcomeStatus,this.outcomeContext);
  actions.append(this.runButton,this.outcome,this.extraButton,this.resultButton);
  this.host.append(top,selectors,this.fields,this.blocked,actions,this.status);
  this.buildForm();
 }

 update(host:HTMLElement,key='',recovery:Recovery|null=null) {
  this.recovery=recovery;
  if (this.host.parentElement!==host) host.replaceChildren(this.host);
  if (!this.config || this.refreshKey!==key) {
   this.refreshKey=key;
   void this.refresh();
  }
  this.paint();
 }

 dispose() {
  clearTimeout(this.saveTimer);
  this.generation++;
  this.refreshAgain=false;
  this.popup?.remove();
  this.host.remove();
 }

 // MARK: - Form and validation

 private button(title:string,action:()=>void) {
  const b=node('button',title); b.type='button'; b.onclick=action; return b;
 }
 private currentAction() { return this.definition.actions.find(action=>action.id===this.actionID); }
 private currentVariant() { return this.currentAction()?.variants.find(variant=>variant.id===this.variantID); }
 private key() { return this.actionID+':'+this.variantID; }
 private title(field:ServiceField) {
  if (field.id==='subscription_id') return this.t('service.subscriptionID');
  if (field.id==='finish_time' && field.kind==='datetime') return this.t('service.endDate');
  return field.title;
 }
 private defaultValue(field:ServiceField) { return field.source==='appVersion'?this.config?.context.appVersion??'':field.defaultValue; }
 private value(field:ServiceField) { return this.drafts[this.key()]?.[field.id]??this.defaultValue(field); }
 private compactFields() {
  const fields=this.currentVariant()?.fields.filter(field=>!field.advanced)??[];
  return [...fields.filter(field=>field.id==='subscription_id'),...fields.filter(field=>field.id!=='subscription_id')].slice(0,2);
 }
 private extraFields() {
  const visible=new Set(this.compactFields().map(field=>field.id));
  return (this.currentVariant()?.fields??[]).filter(field=>!visible.has(field.id));
 }

 private buildForm() {
  const action=this.currentAction();
  this.action.value=this.actionID;
  this.uidLabel.hidden=!!action && !action.usesUID;
  this.variant.replaceChildren(...(action?.variants??[]).map(variant=>new Option(variant.title,variant.id)));
  this.variant.value=this.variantID;
  const fields:HTMLElement[]=[];
  if ((action?.variants.length??0)>1) {
   const label=node('label','','service-field');
   label.append(node('span',this.t('service.mode')),this.variant);
   fields.push(label);
  }
  fields.push(...this.compactFields().map(field=>this.editor(field)));
  this.fields.replaceChildren(...fields);
  this.paint();
 }

 private editor(field:ServiceField) {
  const title=this.title(field),group=node('div','','service-field');
  const label=node('label');
  let input:HTMLInputElement|HTMLSelectElement;
  if (field.choices && !field.customChoice) {
   const select=node('select');
   if (!field.required && !field.choices.some(choice=>!choice.value)) select.append(new Option('—',''));
   for (const choice of field.choices) select.append(new Option(choice.title,choice.value));
   input=select;
  } else {
   const editor=node('input');
   editor.type=field.secret?'password':field.kind==='boolean'?'checkbox':'text';
   editor.autocomplete='off'; editor.spellcheck=false;
   if (field.kind==='integer') editor.inputMode='numeric';
   if (field.kind==='datetime') { editor.placeholder=this.t('service.date.empty'); setTooltip(editor, this.t('service.dateHelp')); }
   input=editor;
  }
  input.id='service-field-'+crypto.randomUUID();
  label.htmlFor=input.id; label.textContent=title;
  if (input instanceof HTMLInputElement && field.kind==='boolean') input.checked=this.value(field)==='true';
  else input.value=this.value(field);
  const key=this.key();
  const changed=()=>{
   const value=input instanceof HTMLInputElement && field.kind==='boolean'?String(input.checked):input.value;
   (this.drafts[key]??={})[field.id]=value;
   if (!this.hasConfirmedEnvironment) (this.unconfirmedFields[key]??={})[field.id]=value;
   this.resultWasEdited=true;
   this.scheduleSave();
  };
  input.oninput=changed;
  const editors=node('div','','service-field-input');
  editors.append(input);
  if (field.customChoice && field.choices?.length) {
   const presets=node('select','','service-presets');
   const name=title+' · '+this.t('service.presets');
   setTooltip(presets, name); presets.setAttribute('aria-label',name);
   presets.append(new Option('▾',''),...field.choices.map(choice=>new Option(choice.title+' · '+choice.value,choice.value)));
   presets.onchange=()=>{
    if (presets.value) { input.value=presets.value; changed(); }
    presets.value='';
   };
   editors.append(presets);
  }
  group.classList.toggle('service-checkbox',field.kind==='boolean');
  group.append(label,editors);
  return group;
 }

 private validationMessage() {
  if (this.localError) return this.localError;
  if (!this.config?.context.namespace) return this.t('service.noEnvironment');
  const action=this.currentAction(),variant=this.currentVariant();
  if (!action || !variant) return this.t('service.chooseAction');
  if (action.usesUID && !validUID(this.uid.value.trim())) return this.t('service.enterUID');
  const invalid=variant.fields.find(field=>!this.validField(field));
  return invalid?this.t('service.checkField').replace('%@',this.title(invalid)):'';
 }

 private validField(field:ServiceField) {
  const draft=this.value(field),value=(field.secret?draft:draft.trim())||this.defaultValue(field);
  if (!value) return !field.required;
  if (new TextEncoder().encode(value).length>4096 || value.includes('\0')) return false;
  if (field.pattern) {
   try { if (!new RegExp(field.pattern).test(value)) return false; }
   catch { return false; }
  }
  if (field.choices && !field.customChoice && !field.choices.some(choice=>choice.value===value)) return false;
  if (field.kind==='integer') return /^[0-9]{1,20}$/.test(value) && BigInt(value)<=18446744073709551615n;
  if (field.kind==='number') return Number.isFinite(Number(value)) && Number(value)>0;
  if (field.kind==='boolean') return value==='true' || value==='false';
  if (field.kind==='datetime') {
   return /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:Z|[+-]\d\d:?\d\d)?$/.test(value) && Number.isFinite(Date.parse(value));
  }
  return true;
 }

 // MARK: - Confirmed environment and request lifetime

 private scheduleSave() {
  this.localError='';
  this.paint();
  clearTimeout(this.saveTimer);
  if (this.config?.context.namespace) this.saveTimer=setTimeout(()=>void this.save(),250);
 }

 private async save(clearRecent=false) {
  const config=this.config,uid=this.uid.value.trim();
  if (!config?.context.namespace || uid && !validUID(uid)) return;
  try {
   const saved=await this.call<Configuration['state']>('panel_service_save',{
    toolID:this.definition.id,context:config.context,uid,drafts:structuredClone(this.drafts),clearRecent
   });
   if (clearRecent && this.config===config && saved) config.state.recent=saved.recent??[];
  } catch {
   if (clearRecent && this.config===config) this.status.textContent=this.t('service.invalid');
  }
 }

 private async refresh() {
  if (this.refreshing) { this.refreshAgain=true; return; }
  this.refreshing=true;
  const generation=this.generation;
  try {
   const config=await this.call<Configuration>('panel_service_configuration',{toolID:this.definition.id});
   if (generation!==this.generation) return;
   const {namespace,appVersion,checkout,profileRevision,sourceRevision}=config.context;
   const identity=JSON.stringify([checkout,profileRevision,namespace,appVersion,sourceRevision]);
   if (this.identity!==identity) {
    const firstConfirmation=!this.hasConfirmedEnvironment && !!namespace;
    const takeUID=firstConfirmation && this.unconfirmedUIDEdited;
    const preparedUID=this.uid.value;
    this.identity=identity;
    this.generation++;
    this.pending=false;
    this.localError='';
    this.resultWasEdited=false;
    this.result=null;
    this.popup?.close();
    clearTimeout(this.saveTimer);
    this.config=config;
    if (namespace || this.hasConfirmedEnvironment) {
     this.drafts=structuredClone(config.state.drafts??{});
     this.uid.value=takeUID?preparedUID:config.state.uid??'';
     this.result=config.state.result??null;
    }
    if (firstConfirmation) {
     this.hasConfirmedEnvironment=true;
     const fields=this.unconfirmedFields;
     this.unconfirmedFields={};
     this.unconfirmedUIDEdited=false;
     for (const [key,values] of Object.entries(fields)) this.drafts[key]={...this.drafts[key],...values};
     if (takeUID || Object.keys(fields).length) void this.save();
    }
    this.buildForm();
   } else {
    this.config=config;
    if (!this.pending && config.state.result && config.state.result.requestID!==this.result?.requestID) {
     this.result=config.state.result;
     this.resultWasEdited=false;
    }
   }
   this.paint();
  } catch {
   if (generation===this.generation) this.status.textContent=this.t('service.unavailable');
  } finally {
   this.refreshing=false;
   if (this.refreshAgain) { this.refreshAgain=false; void this.refresh(); }
  }
 }

 private async run() {
  const action=this.currentAction(),variant=this.currentVariant(),context=this.config?.context;
  if (!action || !variant || !context || this.pending || this.validationMessage()) return;
  clearTimeout(this.saveTimer);
  const generation=this.generation,requestID=crypto.randomUUID(),uid=this.uid.value.trim();
  const parameters={...this.drafts[this.key()]};
  this.pending=true;
  this.paint();
  try {
   await this.save();
   if (generation!==this.generation) return;
   let result=await this.call<Result>('panel_service_run',{toolID:this.definition.id,context,requestID,actionID:action.id,variantID:variant.id,uid,parameters});
   while (generation===this.generation && result.phase==='pending') {
    await new Promise(resolve=>setTimeout(resolve,200));
    if (generation!==this.generation) return;
    result=await this.call<Result>('panel_service_result',{toolID:this.definition.id,context,requestID});
   }
   if (generation!==this.generation) return;
   this.result={...result,actionID:result.actionID??action.id,variantID:result.variantID??variant.id,uid:result.uid??(action.usesUID?uid:'')};
   this.resultWasEdited=false;
   const returnedUID=stringValue(dataField(result.data,'uid'));
   if (action.returnsUID && result.phase==='success' && validUID(returnedUID)) this.uid.value=returnedUID;
   await this.refresh();
  } catch (error) {
   if (generation!==this.generation) return;
   const code=error && typeof error==='object' && 'code' in error?String(error.code):'';
   if (code==='context') { await this.refresh(); return; }
   const phase=code==='servicePersistence'?'persistence':['arguments','namespace','updating'].includes(code)?'failed':'unknown';
   this.result={requestID,phase,actionID:action.id,variantID:variant.id,uid:action.usesUID?uid:''};
   this.resultWasEdited=false;
  } finally {
   if (generation===this.generation) { this.pending=false; this.paint(); }
  }
 }

 // MARK: - Compact status and dialogs

 private resultUID(result:Result) { return result.uid || (result.secretPayload?'':stringValue(dataField(result.data,'uid'))); }
 private contextLabel(result:Result) {
  const title=this.definition.actions.find(action=>action.id===result.actionID)?.title;
  const uid=this.resultUID(result);
  return [title,uid?'UID '+uid:''].filter(Boolean).join(' · ');
 }

 private paint() {
  const action=this.currentAction(),context=this.config?.context,result=this.result;
  const missing=!!context && !context.namespace;
  const current=!!result && !this.resultWasEdited && result.actionID===this.actionID && result.variantID===this.variantID &&
   (!this.resultUID(result) || this.resultUID(result)===this.uid.value.trim());
  const showResult=current && !this.pending && !missing;
  const validation=this.validationMessage();
  this.namespace.textContent=context?.namespace??'';
  setTooltip(this.namespace, this.t('service.environment')+': '+this.namespace.textContent);
  this.blocked.hidden=!missing;
  this.fields.hidden=missing || this.fields.childElementCount===0;
  this.recoverButton.hidden=!this.recovery;
  this.recoverButton.textContent=this.t(this.recovery?.present?'service.openEnvironment':'service.addEnvironment');
  this.runButton.hidden=showResult;
  this.runButton.disabled=this.pending || !!validation;
  this.runButton.textContent=this.pending?this.t('service.pending'):action?.title??this.t('service.run');
  setTooltip(this.runButton, this.pending ? this.t('service.pending') : validation);
  this.extraButton.hidden=!action || showResult || (!missing && this.extraFields().length===0);
  this.extraButton.disabled=this.pending;
  this.resultButton.hidden=!result || this.pending || missing;
  this.resultButton.textContent=this.t(current?'service.details':'service.pastResult');
  this.resultButton.setAttribute('aria-label',this.resultButton.textContent);
  this.resultButton.classList.toggle('service-past',!current);
  this.action.disabled=this.uid.disabled=this.recent.disabled=this.pending;
  this.recent.disabled ||= !context?.namespace;
  this.fields.querySelectorAll<HTMLInputElement|HTMLSelectElement>('input,select').forEach(field=>{field.disabled=this.pending;});
  this.outcome.hidden=!showResult;
  if (showResult && result) {
   this.outcome.dataset.phase=result.phase;
   this.outcomeStatus.textContent=this.t(result.phase==='unknown'?'service.unknown.short':'service.'+result.phase);
   this.outcomeContext.textContent=result.phase==='unknown'?this.t('service.unknown.secondary'):this.contextLabel(result);
   setTooltip(this.outcome, [this.t('service.'+result.phase),this.contextLabel(result)].filter(Boolean).join(' · '));
  }
  this.status.textContent=this.pending||missing||showResult?'':validation;
  this.status.hidden=!this.status.textContent;
 }

 private dialog(title:string,wide=false) {
  this.popup?.remove();
  const opener=document.activeElement;
  const dialog=node('dialog','','service-dialog'),heading=node('div','','service-dialog-heading');
  if(wide)dialog.classList.add('service-dialog-wide');
  dialog.setAttribute('aria-label',title);
  dialog.onkeydown=event=>{if(event.key==='Escape')event.stopPropagation();};
  const close=this.button(this.t('chrome.close'),()=>dialog.close());
  close.className='quiet';
  heading.append(node('h2',title),close);
  dialog.addEventListener('close',()=>{
   if(this.popup!==dialog)return;
   const focus=document.activeElement;
   this.popup=null;
   dialog.remove();
   if((!focus||focus===document.body||dialog.contains(focus))&&opener instanceof HTMLElement&&
      opener.isConnected&&!opener.matches(':disabled'))opener.focus({preventScroll:true});
  },{once:true});
  dialog.append(heading);
  document.body.append(dialog);
  dialog.showModal();
  this.popup=dialog;
  return dialog;
 }

 private showExtra() {
  const action=this.currentAction(),variant=this.currentVariant();
  if (!action || !variant || this.pending) return;
  const dialog=this.dialog(this.t('service.extra'));
  dialog.append(node('p',[action.title,this.uid.value.trim()?'UID '+this.uid.value.trim():''].filter(Boolean).join(' · '),'service-dialog-context'));
  if (action.hint) dialog.append(node('p',action.hint));
  const fields=this.config?.context.namespace?this.extraFields():variant.fields;
  for (const field of fields) dialog.append(this.editor(field));
 }

 private showRecent() {
  const dialog=this.dialog(this.t('service.recent'));
  const recent=this.config?.state.recent??[];
  const list=node('div','','service-dialog-list');
  if(!recent.length)list.append(node('p',this.t('service.recent.empty')));
  for (const item of recent) {
   const pick=this.button([item.uid,item.contact].filter(Boolean).join(' · '),()=>{
    this.uid.value=item.uid;
    if (item.contact && !item.contact.includes('@')) {
     for (const action of this.definition.actions) for (const variant of action.variants) {
      if (variant.fields.some(field=>field.id==='phone')) (this.drafts[action.id+':'+variant.id]??={}).phone=item.contact;
     }
    }
    dialog.close();
    this.buildForm();
    this.scheduleSave();
   });
   pick.className='quiet';
   list.append(pick);
  }
  dialog.append(list);
  const clear=this.button(this.t('service.clearRecent'),()=>{void this.save(true);dialog.close();});
  clear.disabled=!this.config?.state.recent?.length;
  dialog.append(clear);
 }

 private showResult() {
  const result=this.result;
  if (!result) return;
  const hasSecrets=!!result.secretPayload||JSON.stringify(maskServiceSecrets(result.data))!==JSON.stringify(result.data);
  const dialog=this.dialog(this.t(hasSecrets?'service.result.secret':'service.result'),true),body=node('pre'),reveal=node('input');
  const copyStatus=node('span','','service-copy-status');
  copyStatus.setAttribute('role','status');
  const copyValue=async(value:string)=>{
   try{await navigator.clipboard.writeText(value);copyStatus.textContent=this.t('service.copied');}
   catch{copyStatus.textContent=this.t('service.copy.failed');}
  };
  reveal.type='checkbox';
  const label=node('label',this.t('service.reveal'),'service-dialog-reveal');
  label.prepend(reveal);
  dialog.append(node('p',this.contextLabel(result)),node('p',[this.t('service.'+result.phase),result.namespace].filter(Boolean).join(' · ')));
  if (result.subscriptionID) dialog.append(node('p',this.t('service.subscriptionID')+': '+result.subscriptionID));
  const sensitive:{value:HTMLElement;copy:HTMLButtonElement;raw:string}[]=[];
  for (const key of ['uid','email','phone','password','session','token','code','auth_code']) {
   const raw=stringValue(dataField(result.data,key));
   if (!raw) continue;
   const hidden=result.secretPayload || secretKey(key);
   const row=node('div','','service-actions'),value=node('span',hidden?'••••••':raw);
   const copy=this.button(this.t('service.copy'),()=>void copyValue(raw));
   if (hidden) sensitive.push({value,copy,raw});
   row.append(node('span',key),value,copy); dialog.append(row);
  }
  const json=()=>JSON.stringify(reveal.checked?result.data:result.secretPayload?'••••••':maskServiceSecrets(result.data),null,2)??'';
  const paint=()=>{
   body.textContent=json();
   for (const item of sensitive) {
    item.value.textContent=reveal.checked?item.raw:'••••••';
    item.copy.disabled=!reveal.checked;
   }
  };
  reveal.onchange=paint;
  if(hasSecrets)dialog.append(label);
  const actions=node('div','','service-actions');
  actions.append(this.button(this.t('service.copyJSON'),()=>void copyValue(json())),copyStatus);
  dialog.append(body,actions);
  paint();
 }
}
