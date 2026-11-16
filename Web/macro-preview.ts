// Created by Василий Маслов on 15.11.2026.
import {button, element, field, setTooltip} from './ui-kit';
import {afterRetroPointerRelease} from './retro-interactions';
import {panelIsHidden} from './panel-visibility';

const stepNames: Record<string,string> = {rebase:'Rebase', bootstrap:'Bootstrap', push:'Push', jenkins:'АТ в Jenkins'};
type Node = {id:string; step:string; value:string; askAtLaunch:boolean};
type Entry = {
 id:string; revision:number; title:string; author:string; appearance:{emoji:string;tone:string};
 nodes:Node[]; stars:number; weekly:number; starred:boolean;
};
type PushConfirmation = {id:string; oldSHA:string; newSHA:string; remoteChanged:boolean; remote?:string};
const conflictAgents = {codex:'Codex',claude:'Claude Code',glm:'GLM'} as const;
type ConflictHandoff = {checkoutPath:string; instructions:string; agent?:keyof typeof conflictAgents};
type Run = {id:string; macroID:string; title:string; phase:string; nodes:Node[]; step:number; branch?:string; failure?:string; conflictHandoff?:ConflictHandoff; pushConfirmation?:PushConfirmation; live?:boolean; acceptedURL?:string};
type HistoryItem = {id:string; macroID:string; startedAt?:number; branch?:string; phase:string; step?:string; completedStages:number; totalStages:number; jenkinsURL?:string};
export type MacroPreviewSnapshot = {
 entries:Entry[]; pins:{ids:string[];revision:number}; run?:Run; message?:string;
 history?:HistoryItem[]; historyNotice?:string;
 checkout:string; branch:string; colors:Record<string,string>; profileBootstrap?:boolean; live?:boolean; jenkinsJob?:string;
};
type Send = (command:Record<string,unknown>)=>Promise<MacroPreviewSnapshot>;
function active(run?:Run){return !!run&&['working','conflict','push','interrupted'].includes(run.phase);}
function actionTitle(run:Run){
 if(run.phase==='push')return 'Подтвердить push';
 if(run.phase==='conflict')return 'Конфликт rebase';
 if(run.phase==='interrupted')return 'Продолжить';
 return stepNames[run.nodes[run.step]?.step]??'Ход запуска';
}
function currentStage(run:Run){
 if(run.phase==='conflict')return 'Разрешить конфликт rebase';
 if(run.phase==='push')return 'Подтвердить push';
 if(run.phase==='interrupted')return 'Продолжить макрос';
 const step=stepNames[run.nodes[run.step]?.step];
 return step?`${step} · ${run.step+1}/${run.nodes.length}`:'Ход запуска';
}
function status(run:Run){
 if(run.phase==='failed')return run.failure??'Запуск остановлен';
 if(run.phase==='interrupted')return run.failure??'Макрос прерван. Его можно продолжить.';
 if(run.phase==='push'&&run.pushConfirmation?.remoteChanged)return 'Удалённая ветка изменилась. Сверьте SHA и подтвердите push заново.';
 const labels:Record<string,string>={conflict:'Конфликт rebase',push:'Требуется подтверждение push',accepted:'Jenkins принял запуск',completed:'Выполнено',cancelled:'Отменено'};
 return labels[run.phase]??((stepNames[run.nodes[run.step]?.step]??'В работе')+' · '+(run.step+1)+'/'+run.nodes.length);
}

const historyDate = new Intl.DateTimeFormat('ru-RU',{dateStyle:'short',timeStyle:'short'});
const historyLabels: Record<string,string> = {
 working:'В работе', conflict:'Конфликт', push:'Ожидает подтверждения', interrupted:'Прервано',
 accepted:'Jenkins принял запуск', completed:'Выполнено', failed:'Ошибка', cancelled:'Отменено'
};

function jenkinsLink(value?:string) {
 if(!value)return undefined;
 try{
  const url=new URL(value);
  if(url.protocol!=='https:'||url.username||url.password)return undefined;
  const link=element('a','Открыть запуск Jenkins');
  link.href=url.href;link.target='_blank';link.rel='noopener noreferrer';
  return link;
 }catch{return undefined;}
}

function completedStages(run:Run) {
 return run.phase==='accepted'||run.phase==='completed' ? run.nodes.length : Math.min(run.step,run.nodes.length);
}

/** Each marker reports a confirmed step or the state of the current step. */
function stageSegments(run:Run,withHelp=false) {
 const completed=completedStages(run);
 return run.nodes.map((node,index)=>{
  const segment=element('span','','macro-preview-stage');
  segment.dataset.state=index<completed?'done':index!==run.step?'pending':
   run.phase==='working'?'working':active(run)?'paused':run.phase==='failed'?'failed':
   run.phase==='cancelled'?'cancelled':'pending';
  if(withHelp)setTooltip(segment,stepNames[node.step]??node.step);
  return segment;
 });
}

/** The Codex launcher displays the same run and opens the same native Always-on window as macOS. */
export class MacroPreviewPanel {
 readonly host=element('section','','card macro-preview');
 private readonly title=element('div','','macro-preview-header');
 private readonly grid=element('div','','macro-preview-grid');
 private readonly stages=element('div','','macro-preview-stages');
 private readonly notice=element('p','','macro-preview-notice');
 private readonly popup=element('div','','macro-preview-popover');
 private readonly catalog=element('dialog','','macro-preview-catalog');
 private state?:MacroPreviewSnapshot;
 private fingerprint='';
 private wide=false;
 private editing=false;
 private picked?:string;
 private editPage=0;
 private capacity=8;
 private wideBeforeEditing=false;
 private popupAnchor?:HTMLButtonElement;
 private runOpen=false;
 private highlighted?:string;
 private top=false;
 private search='';
 private requestPending=false;
 private pendingScope?:string;
 private measuredWidth=0;
 private placement?:{wide:boolean;scope:string;checkout:string;branch:string};

 constructor(private readonly send:Send, private readonly fail:(error:unknown)=>void,
             private readonly refreshRun:()=>void) {
  this.host.hidden=true;
  this.host.setAttribute('aria-label','Макросы');
  this.popup.setAttribute('popover','auto');
  this.popup.addEventListener('toggle',()=>{
   if(!this.popup.matches(':popover-open')){
    this.runOpen=false;
    this.popupAnchor?.focus();
    this.popupAnchor=undefined;
   }
  });
  this.notice.setAttribute('role','status');
  this.notice.hidden=true;
  this.host.append(this.title,this.grid,this.stages,this.notice,this.popup,this.catalog);
  new ResizeObserver(()=>{
   if(this.state&&this.host.clientWidth!==this.measuredWidth)this.render();
  }).observe(this.host);
 }

 get isWorking(){return this.state?.run?.phase==='working';}

 update(state?:MacroPreviewSnapshot) {
  // Ignore polling snapshots while a control is committing a newer response.
  if(this.requestPending&&this.pendingScope===this.placement?.scope)return;
  this.replace(state);
 }

 place(placement?:{wide:boolean;scope:string;checkout:string;branch:string}) {
  const previous=this.placement;
  this.placement=placement;
  if(previous?.scope!==placement?.scope){
   this.editing=false;this.picked=undefined;this.editPage=0;
   this.replace(undefined);
  }else if(this.state&&previous?.wide!==placement?.wide)this.render();
 }

 private replace(state?:MacroPreviewSnapshot) {
  const fingerprint=JSON.stringify(state)??'';
  if(fingerprint===this.fingerprint)return;
  this.fingerprint=fingerprint;
  this.state=state;
  this.host.hidden=!state;
  if(state){
   this.render();
   if(this.runOpen&&this.popup.matches(':popover-open'))this.runContents();
   else {
    const history=this.popup.querySelector<HTMLElement>('[data-macro-history]');
    if(history?.dataset.macroHistory)this.renderHistory(history,history.dataset.macroHistory);
   }
   if(this.catalog.open)this.renderCatalog();
  }else{
   if(this.popup.matches(':popover-open'))this.popup.hidePopover();
   if(this.catalog.open)this.catalog.close();
  }
 }

 private async command(operation:string,fields:Record<string,unknown>={}) {
  if(this.requestPending)return;
  this.requestPending=true;
  const scope=this.placement?.scope;
  this.pendingScope=scope;
  try{
   const state=await this.send({operation,...fields,live:this.state?.live===true});
   if(scope===this.placement?.scope)this.replace(state);
  }catch(error){this.fail(error);}
  finally{
   this.requestPending=false;
   this.pendingScope=undefined;
   if(scope===this.placement?.scope&&['launch','resolve','checkRebase','resume','confirmPush','cancel'].includes(operation))this.refreshRun();
  }
 }

 private render() {
  const state=this.state!;
  const wide=this.editing||(this.placement?.wide??this.wide);
  this.host.classList.toggle('macro-preview-wide',wide);
  this.measuredWidth=this.host.clientWidth;
  const width=Math.max(0,this.measuredWidth-24);
  const gap=wide?7:8;
  const minimumEdge=wide?38:42;
  const columns=Math.max(1,Math.min(wide?10:4,Math.floor((width+gap)/(minimumEdge+gap))));
  const edge=Math.max(0,Math.min(52,(width-gap*(columns-1))/columns));
  this.host.style.setProperty('--macro-columns',String(columns));
  this.host.style.setProperty('--macro-edge',edge+'px');
  this.host.style.setProperty('--macro-gap',gap+'px');
  const capacity=this.capacity=2*columns;
  const lastPage=Math.max(0,Math.ceil(state.pins.ids.length/capacity)-1);
  this.editPage=this.editing?Math.min(this.editPage,lastPage):0;
  const start=this.editPage*capacity;
  const visible=state.pins.ids.slice(start,start+capacity);
  const run=state.run;
  const focus=this.host.contains(document.activeElement)?(document.activeElement as HTMLElement)?.dataset.macroFocus:undefined;
  const head=element('strong','Макросы');
  this.title.replaceChildren(head,element('span','','macro-preview-spacer'));
  this.stages.replaceChildren();
  if(run&&!this.editing) {
   const running=active(run);
   const action=running?actionTitle(run):status(run);
   const completed=completedStages(run);
   const open=this.control(action+' ›','running',anchor=>this.openRun(anchor),action);
   open.className='macro-preview-current-action';
   open.dataset.phase=run.phase;
   setTooltip(open,currentStage(run));
   const count=element('span',completed+'/'+run.nodes.length,'macro-preview-stage-count');
   count.setAttribute('aria-hidden','true');
   this.title.append(open,count);
   const stages=this.control('','progress',anchor=>this.openRun(anchor),
    'Этапы макроса: '+completed+' из '+run.nodes.length+'. '+action);
   setTooltip(stages,'Открыть ход запуска · '+currentStage(run));
   stages.append(...stageSegments(run,true));
   this.stages.append(stages);
  }
  if(this.editing) {
   this.title.append(this.control('←','left',()=>this.moveSelected(-1),'Переместить раньше'),
    this.control('→','right',()=>this.moveSelected(1),'Переместить позже'),
    this.control('×','unpin',()=>{if(this.picked)this.edit('unpin',this.picked);},'Открепить'));
   if(lastPage>0)this.title.append(this.control((this.editPage+1)+'/'+(lastPage+1),'edit-page',()=>{
    this.editPage=(this.editPage+1)%(lastPage+1);this.picked=undefined;this.render();
   },'Следующая страница закреплений'));
  }
  const menu=this.control('⋯','menu',anchor=>this.openMenu(anchor),'Меню макросов');
  this.title.append(menu);
  this.grid.replaceChildren();
  for(const id of visible){
   const entry=state.entries.find(item=>item.id===id);
   const running=run&&active(run)&&run.macroID===id;
   const title=entry?.title??'Закреплённый макрос недоступен';
   const label=title+(running?' · '+currentStage(run):'');
   const tile=this.control(entry?.appearance.emoji??'⚡',id,anchor=>{
    if(this.editing){this.picked=id;this.render();}
    else if(running)this.openRun(anchor);
    else if(entry)this.review(anchor,entry);
   },running?'Управлять: '+title:title);
   tile.className='macro-preview-square';
   tile.firstChild?.remove();
   const icon=element('span',entry?.appearance.emoji??'⚡');
   icon.setAttribute('aria-hidden','true');
   tile.append(icon);
   const fill=entry?state.colors[entry.appearance.tone]:undefined;
   if(fill&&/^#[a-f0-9]{6}$/i.test(fill))tile.style.setProperty('--macro-fill',fill);
   if(!entry&&!running&&!this.editing)tile.setAttribute('aria-disabled','true');
   if(running)tile.append(element('span','▸','macro-preview-marker'));
   if(this.editing){tile.draggable=true;tile.setAttribute('aria-pressed',String(id===this.picked));tile.ondragstart=event=>event.dataTransfer?.setData('text/x-mimic-macro',id);
    tile.ondragover=event=>event.preventDefault();tile.ondrop=event=>{event.preventDefault();const from=event.dataTransfer?.getData('text/x-mimic-macro');if(from)this.reorder(from,state.pins.ids.indexOf(id));};}
   setTooltip(tile,label);
   this.grid.append(tile);
  }
  if(visible.length<capacity){
   const add=this.control('+','add',()=>this.openCatalog(),'Добавить макрос');
   setTooltip(add,'Открыть каталог макросов для добавления');
   add.className='macro-preview-square macro-preview-add';
   this.grid.append(add);
  }
  this.notice.hidden=!state.message;
  this.notice.textContent=state.message??'';
  if(focus)this.findControl(focus)?.focus({preventScroll:true});
  if(this.popupAnchor&&this.popup.matches(':popover-open')){
   const nextAnchor=this.findControl(this.popupAnchor.dataset.macroFocus??'')??menu;
   this.popupAnchor=nextAnchor;
   this.position(this.popup,nextAnchor);
  }
 }

 private control(visual:string,key:string,action:(control:HTMLButtonElement)=>void,name?:string) {
  const node=button(visual,()=>action(node));
  node.dataset.macroFocus=key;
  if(name)node.setAttribute('aria-label',name);
  return node;
 }

 private findControl(key:string) {
  return Array.from(this.host.querySelectorAll<HTMLButtonElement>('[data-macro-focus]')).find(node=>node.dataset.macroFocus===key);
 }

 private position(node:HTMLElement,anchor:HTMLElement) {
  const bounds=anchor.getBoundingClientRect(),width=node.offsetWidth;
  node.style.left=Math.max(8,Math.min(bounds.left,window.innerWidth-width-8))+'px';
  const top=bounds.bottom+6+node.offsetHeight<=window.innerHeight-8?bounds.bottom+6:Math.max(8,bounds.top-node.offsetHeight-6);
  node.style.top=top+'px';
 }

 private openPopup(anchor:HTMLButtonElement,contents:HTMLElement[]) {
  this.popupAnchor=anchor;
  this.popup.replaceChildren(...contents);
  afterRetroPointerRelease(()=>{
   if(this.popupAnchor!==anchor||!anchor.isConnected||this.host.hidden||panelIsHidden())return;
   if(!this.popup.matches(':popover-open'))this.popup.showPopover();
   this.position(this.popup,anchor);
   this.popup.querySelector<HTMLElement>('button,input')?.focus();
  });
 }

 private openMenu(anchor:HTMLButtonElement) {
  this.runOpen=false;
  const close=(action:()=>void)=>()=>{this.popup.hidePopover();action();};
  const controls=[
   button('Каталог макросов',close(()=>this.openCatalog())),
   button(this.editing?'Готово':'Настроить закрепления',close(()=>{
    if(!this.editing){this.wideBeforeEditing=this.wide;this.wide=true;}else this.wide=this.wideBeforeEditing;
    this.editing=!this.editing;this.picked=undefined;this.render();
   }))
  ];
  if(!this.placement)controls.splice(1,0,button(this.wide?'Плитка Mini':'Широкая плитка',close(()=>{this.wide=!this.wide;this.editing=false;this.render();})));
  if(this.state?.run&&!active(this.state.run))controls.push(button('Результат запуска',()=>this.openRun(anchor)));
  this.openPopup(anchor,controls);
 }

 private openCatalog() {
  this.renderCatalog();if(!this.catalog.open)this.catalog.showModal();
 }

 private renderCatalog() {
  const state=this.state!;
  const entries=state.entries.filter(item=>(!this.top||item.weekly>0)&&item.title.toLocaleLowerCase().includes(this.search.toLocaleLowerCase()));
  entries.sort((a,b)=>this.top?(b.weekly-a.weekly||b.stars-a.stars||a.id.localeCompare(b.id)):a.title.localeCompare(b.title));
  const visible=this.top?entries.slice(0,10):entries;
  const selected=visible.find(item=>item.id===this.highlighted)??visible[0];
  const wasSearch=this.catalog.contains(document.activeElement)&&(document.activeElement as HTMLElement).tagName==='INPUT';
  const search=field('Найти макрос',this.search);
  search.input.oninput=()=>{
   const caret=search.input.selectionStart;this.search=search.input.value;this.renderCatalog();
   if(caret!==null)this.catalog.querySelector('input')?.setSelectionRange(caret,caret);
  };
  const close=button('Закрыть',()=>this.catalog.close());
  const filters=element('div','','macro-preview-catalog-filters');
  filters.append(button('Все макросы',()=>{this.top=false;this.renderCatalog();},!this.top),
   button('Топ недели',()=>{this.top=true;this.renderCatalog();},this.top),search.host);
  const list=element('div','','macro-preview-catalog-list');
  for(const [index,item] of visible.entries()){
   const row=element('div','','macro-preview-catalog-row');
   row.classList.toggle('selected',selected?.id===item.id);
   const mark=element('span',item.appearance.emoji,'macro-preview-catalog-mark');
   mark.setAttribute('aria-hidden','true');
   const fill=state.colors[item.appearance.tone];
   if(fill&&/^#[a-f0-9]{6}$/i.test(fill))mark.style.backgroundColor=fill;
   const pick=button(item.title,()=>{
    this.highlighted=item.id;
    this.renderCatalog();
    if(matchMedia('(max-width:520px)').matches){
     this.catalog.querySelector<HTMLElement>('.macro-preview-catalog-detail h3')?.focus();
    }else{
     this.catalog.querySelector<HTMLElement>('[data-macro-catalog-item="'+CSS.escape(item.id)+'"]')?.focus({preventScroll:true});
    }
   });
   pick.setAttribute('aria-pressed',String(selected?.id===item.id));
   pick.dataset.macroCatalogItem=item.id;
   if(this.top)row.append(element('span',String(index+1)));
   row.append(mark,pick);
   if(this.top)row.append(element('span','+'+item.weekly));
   row.append(this.star(item));
   list.append(row);
  }
  if(!visible.length)list.append(element('p','Макросы не найдены'));
  const split=element('div','','macro-preview-catalog-split');
  split.append(list);
  if(selected) {
   const detail=element('div','','macro-preview-catalog-detail');
   const title=element('h3',selected.title);
   title.tabIndex=-1;
   const actions=element('div','','macro-preview-action-row');
   actions.append(button('К запуску',()=>{
    this.catalog.close();
    const anchor=this.findControl(selected.id)??this.findControl('menu');
    if(anchor)this.review(anchor,selected);
   },active(state.run),'primary'),
   button(state.pins.ids.includes(selected.id)?'Закреплён':'Закрепить',()=>this.edit('pin',selected.id),state.pins.ids.includes(selected.id)),
   this.star(selected));
   detail.append(title,element('p',selected.author+' · '+selected.weekly+' за 7 дней'),
    element('p',selected.nodes.map(node=>stepNames[node.step]).join(' → ')),actions);
   split.append(detail);
  }
  const heading=element('div','','macro-preview-header');
  heading.append(element('h2','Макросы'),element('span','','macro-preview-spacer'),close);
  this.catalog.replaceChildren(heading,element('p',state.live?'Локальный каталог профиля':'DemoApp · имитация каталога профиля'),filters,split);
  if(wasSearch)search.input.focus({preventScroll:true});
 }

 private star(item:Entry) {
  const node=button((item.starred?'★ ':'☆ ')+item.stars,()=>void this.command('star',{macroID:item.id,starred:!item.starred}));
  node.setAttribute('aria-label',(item.starred?'Снять звезду: ':'Поставить звезду: ')+item.title);
  return node;
 }

 private edit(operation:'pin'|'unpin',macroID:string) {
  return this.command(operation,{macroID,revision:this.state!.pins.revision});
 }

 private moveSelected(amount:number) {
  if(!this.picked)return;
  this.reorder(this.picked,this.state!.pins.ids.indexOf(this.picked)+amount);
 }

 private reorder(id:string,to:number) {
  const ids=[...this.state!.pins.ids],from=ids.indexOf(id);
  if(from<0||from===to||to<0||to>=ids.length)return;
  ids.splice(from,1);ids.splice(to,0,id);
  this.picked=id;
  this.editPage=Math.floor(to/this.capacity);
  void this.command('reorder',{pins:ids,revision:this.state!.pins.revision});
 }

 private review(anchor:HTMLButtonElement,item:Entry) {
  const state=this.state!,answers:Record<string,HTMLInputElement>={};
  const realCheckout=state.live||(state.profileBootstrap&&item.id==='preview-1');
  this.runOpen=false;
  const elements:HTMLElement[]=[element('h3','Обзор запуска'),element('strong',item.title),
   element('p',realCheckout?(this.placement?this.placement.checkout+' · '+this.placement.branch:'Изолированная копия выбранного checkout'):state.checkout+' · '+state.branch),
   element('p',item.nodes.map(node=>stepNames[node.step]).join(' → '))];
  for(const node of item.nodes){
   if(node.askAtLaunch){const input=field(stepNames[node.step],node.value);answers[node.id]=input.input;elements.push(input.host);}
   else if(node.value)elements.push(element('p',stepNames[node.step]+' · '+node.value));
  }
  if(item.nodes.some(node=>node.step==='jenkins')){
   elements.push(element('p','Jenkins · '+(state.live?(state.jenkinsJob??'задание не настроено'):'ios-ui-tests (имитация)')));
   if(state.live)elements.push(element('p','Jenkins получает имя ветки и может взять более новый SHA, если она сдвинется после сверки.'));
  }
  const conflict=element('input');conflict.type='checkbox';
  if(!realCheckout&&item.nodes.some(node=>node.step==='rebase')){
   const label=element('label','Создать конфликт rebase');label.prepend(conflict);elements.push(label);
  }
  if(realCheckout){
   elements.push(element('p','Локальные шаги выполняются в копии checkout.'));
   if(item.nodes.some(node=>node.step==='bootstrap'))elements.push(element('p','Bootstrap из профиля может закрыть Xcode.'));
   if(item.nodes.some(node=>node.step==='push'))elements.push(element('p',state.live?'Push в origin потребует подтверждения SHA.':'Push выполняется в тестовый origin.'));
  }else elements.push(element('p','Git работает во временных репозиториях. Bootstrap и Jenkins имитируются.'));
  const actions=element('div','','macro-preview-action-row');
  actions.append(button('Запустить макрос',()=>void (async()=>{
   const runID=crypto.randomUUID().toUpperCase();
   await this.command('launch',{macroID:item.id,revision:item.revision,runID,conflict:conflict.checked,
    answers:Object.fromEntries(Object.entries(answers).map(([id,input])=>[id,input.value]))});
   const current=this.state?.run;if(current?.id===runID)this.openRun(this.popupAnchor??anchor);
  })(),active(state.run),'primary'),this.alwaysOn(item.id));
  elements.push(actions,button('Отмена',()=>this.popup.hidePopover()),this.historySection(item.id));
  this.openPopup(anchor,elements);
 }

 private openRun(anchor:HTMLButtonElement) {
  this.runOpen=true;
  this.openPopup(anchor,this.runElements());
 }

 private runContents() {
  const focus=document.activeElement as HTMLElement|null;
  const label=this.popup.contains(focus)?focus?.textContent:undefined;
  this.popup.replaceChildren(...this.runElements());
  if(this.popupAnchor)this.position(this.popup,this.popupAnchor);
  if(label){
   const buttons=Array.from(this.popup.querySelectorAll('button'));
   (buttons.find(node=>node.textContent===label)??buttons.find(node=>node.textContent==='Копировать инструкцию'))?.focus();
  }
 }

 private runElements() {
  const state=this.state!,run=state.run;
  const close=button('Закрыть',()=>this.popup.hidePopover());
  if(!run)return [close];
  const stageStatus=element('p',status(run),'macro-preview-run-status');
  stageStatus.dataset.phase=run.phase;
  const contents:HTMLElement[]=[element('h3',run.title),stageStatus];
  if(run.nodes.length){
   const progress=element('div','','macro-preview-run-progress');
   progress.setAttribute('role','img');
   progress.setAttribute('aria-label','Завершено '+completedStages(run)+' из '+run.nodes.length);
   progress.append(...stageSegments(run));
   contents.push(progress);
  }
  if(run.phase==='conflict'){
   const handoff=run.conflictHandoff;
   if(handoff?.agent){
    const copy=button('Копировать инструкцию',()=>void navigator.clipboard.writeText(handoff.instructions).then(
     ()=>{copy.textContent='Скопировано';},
     ()=>{instructions.hidden=false;instructions.focus();instructions.select();}
    ));
    const instructions=element('textarea');
    instructions.value=handoff.instructions;instructions.readOnly=true;instructions.hidden=true;
    instructions.setAttribute('aria-label','Инструкция для помощника');
    contents.push(element('p','Передайте инструкцию в '+conflictAgents[handoff.agent]+'. Mimic продолжит после проверки Git.'),
     element('p',handoff.checkoutPath,'mono'),copy,instructions,
     button('Проверить rebase',()=>void this.command('checkRebase',{runID:run.id})));
    if(run.failure)contents.push(element('p',run.failure));
   }else{
    contents.push(element('p',handoff?'Выберите помощника для разрешения конфликта в копии ветки.':'Выберите помощника. В демо Mimic сам применит тестовое исправление.'));
    for(const agent of Object.values(conflictAgents))contents.push(button(agent==='GLM'?'GLM · OpenCode':agent,
     ()=>void this.command('resolve',{runID:run.id,agent})));
   }
  }
  const confirmation=run.pushConfirmation;
  if(run.phase==='push'&&confirmation){
   contents.push(element('p',(confirmation.remote??'Тестовый origin')+' · '+(run.branch??state.branch)),
    element('p',confirmation.oldSHA?'Удалённый SHA '+confirmation.oldSHA:'Новая удалённая ветка','mono'),element('p','Локальный SHA '+confirmation.newSHA,'mono'),
    button('Подтвердить push',()=>void this.command('confirmPush',{
     runID:run.id,confirmationID:confirmation.id,oldSHA:confirmation.oldSHA,newSHA:confirmation.newSHA,
    }),false,'primary'));
  }
  if(run.phase==='interrupted')contents.push(button('Продолжить',()=>void this.command('resume',{runID:run.id}),false,'primary'));
  const link=jenkinsLink(run.acceptedURL??(run.phase==='accepted'&&!run.live?'https://jenkins.example.invalid/job/ios-ui-tests/42/':undefined));
  if(link)contents.push(link);
  const actions=element('div','','macro-preview-action-row');
  if(active(run))actions.append(button('Отменить макрос',()=>void this.command('cancel',{runID:run.id})));
  actions.append(this.alwaysOn(run.macroID));
  contents.push(actions,this.historySection(run.macroID,run.id),close);
  return contents;
 }

 private historySection(macroID:string,exclude?:string) {
  const section=element('section','','macro-preview-history');
  section.dataset.macroHistory=macroID;
  this.renderHistory(section,macroID,exclude);
  return section;
 }

 private renderHistory(section:HTMLElement,macroID:string,exclude?:string) {
  const state=this.state!;
  const items=state.history?.filter(item=>item.macroID===macroID&&item.id!==exclude)??[];
  const signature=JSON.stringify([items,state.historyNotice]);
  if(section.dataset.historySignature===signature)return;
  section.dataset.historySignature=signature;
  const contents:HTMLElement[]=[element('h4','Недавние запуски')];
  if(state.historyNotice)contents.push(element('p',state.historyNotice));
  if(items.length){
   const list=element('ul','','macro-preview-history-list');
   for(const item of items){
    const row=element('li');
    const summary=[historyLabels[item.phase],item.step&&stepNames[item.step],`${item.completedStages} из ${item.totalStages}`];
    row.append(element('p',summary.filter(Boolean).join(' · ')));
    if(item.startedAt!==undefined)row.append(element('p',historyDate.format(item.startedAt*1000),'macro-preview-history-meta'));
    if(item.branch)row.append(element('p',item.branch,'macro-preview-history-meta'));
    const link=jenkinsLink(item.jenkinsURL);
    if(link)row.append(link);
    list.append(row);
   }
   section.replaceChildren(...contents,list);
  }else{
   if(!state.historyNotice)contents.push(element('p','Пока нет записей','macro-preview-history-meta'));
   section.replaceChildren(...contents);
  }
 }

 private alwaysOn(macroID:string){
  return button('Всегда сверху',()=>void this.command('alwaysOn',{macroID}));
 }
}
