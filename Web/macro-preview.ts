// Created by Василий Маслов on 15.11.2026.
import {button, element, field, setTooltip} from './ui-kit';
import {afterRetroPointerRelease} from './retro-interactions';
import {panelIsHidden} from './panel-visibility';

const stepNames: Record<string,string> = {
 rebase:'Rebase', bootstrap:'Bootstrap', buildIOS:'Собрать iOS', push:'Push', jenkins:'АТ в Jenkins',profileAction:'Действие профиля',
 buildForTesting:'Собрать тестовые таргеты',selectedTests:'Запустить сохранённые тесты',openSimulator:'Открыть сборку в симуляторе',
 buildWarnings:'Проверить предупреждения сборки',swiftFormat:'Проверить SwiftFormat',localizationCheck:'Найти новые хардкоды',
 agentReview:'Запустить ИИ-ревью',waitJenkins:'Дождаться результата Jenkins',gitLabPipeline:'Проверить pipeline GitLab',
 mergeRequestSummary:'Подготовить сводку для MR'
};
type Node = {id:string; step:string; value:string; askAtLaunch:boolean; actionID?:string; actionTitle?:string; rebaseBase?:string};
function stepName(node:Pick<Node,'step'|'actionTitle'>){return node.actionTitle??stepNames[node.step]??node.step;}
type Entry = {
 id:string; revision:number; title:string; author:string; appearance:{emoji:string;tone:string};
 nodes:Node[]; stars:number; weekly:number; starred:boolean;
};
type PushConfirmation = {id:string; oldSHA:string; newSHA:string; remoteChanged:boolean; remote?:string};
const conflictAgents = {codex:'Codex',claude:'Claude Code',glm:'GLM'} as const;
type ConflictHandoff = {checkoutPath:string; instructions:string; agent?:keyof typeof conflictAgents};
type BuildIssue = {outcome:'notStarted'|'failed'|'resultUnavailable'; short:string; cause:string; nextStep:string; resourceName?:string};
type BuildAttempt = {id:string; status:string; exitCode?:number; message?:string; issue?:BuildIssue};
type ResourceRecovery = {name:string; message:string};
type DiagnosticsArtifact = 'report'|'patch'|'agentReview';
type ProfileAttempt = {id:string; message:string; diagnosticsArtifacts?:DiagnosticsArtifact[]; reviewOutcome?:'clean'|'findings'|'failed'; agentReviewFailed?:boolean};
type StepResult = {sha?:string; previousSHA?:string; jenkinsURL?:string; message?:string; builds?:BuildAttempt[]; buildIssue?:BuildIssue; resourceRecoveries?:ResourceRecovery[];profileActions?:ProfileAttempt[];remoteOutcome?:string;extended?:{id:string;url?:string}[]};
type Run = {id:string; macroID:string; title:string; phase:string; nodes:Node[]; step:number; branch?:string; failure?:string; buildIssue?:BuildIssue; restoringResource?:string; stepResults?:Record<string,StepResult>; conflictHandoff?:ConflictHandoff; pushConfirmation?:PushConfirmation; live?:boolean; acceptedURL?:string; stopsAfterReconciliation?:boolean; diagnosticsTaskID?:string; diagnosticsStage?:string};
type StepDetail = {step:string; actionTitle?:string; status:string; result?:StepResult};
type HistoryItem = {id:string; macroID:string; startedAt?:number; branch?:string; phase:string; step?:string;
 completedStages:number; totalStages:number; jenkinsURL?:string; revision?:number; steps?:StepDetail[]};
type RecoveryAction = 'continueRun'|'checkPush'|'checkJenkins'|'checkBuild'|'retryBuild'|'restoreBuildResource'|'checkBuildResource'|'checkProfileAction'|'retryProfileAction'|'retryAgentReview'|'checkSavedStep'|'retrySavedStep';
export type MacroPreviewSnapshot = {
 entries:Entry[]; pins:{ids:string[];revision:number}; run?:Run; message?:string;
 descriptions?:Record<string,string>;
 history?:HistoryItem[]; historyNotice?:string; alwaysOnMacroIDs?:string[]; recoveryAction?:RecoveryAction;
 profileActionAttemptID?:string;
 diagnosticsActionIDs?:string[];
 reviewCheckActionIDs?:string[];
 agentReviewActionIDs?:string[];
 diagnosticsReview?:{id:string;macroID:string;tag?:string;sha?:string;baseSHA?:string;ancestor?:string;error?:string};
 recoveryOnly?:boolean;
 checkoutBlocker?:string;
 iosBuildPreset?:{scheme:string;configuration:string};
 checkout:string; branch:string; colors:Record<string,string>; profileBootstrap?:boolean; live?:boolean; jenkinsJob?:string;
};
type Send = (command:Record<string,unknown>)=>Promise<MacroPreviewSnapshot>;
function active(run?:Run){return !!run&&['working','conflict','push','interrupted'].includes(run.phase);}
function actionTitle(run:Run){
 if(run.phase==='push')return 'Подтвердить push';
 if(run.phase==='conflict')return 'Конфликт rebase';
 if(run.phase==='interrupted')return run.stopsAfterReconciliation?'Сверить отправку':run.buildIssue?.short??'Продолжить';
 return run.diagnosticsStage??run.restoringResource??(run.nodes[run.step]?stepName(run.nodes[run.step]):'Ход запуска');
}
function currentStage(run:Run){
 if(run.phase==='conflict')return 'Разрешить конфликт rebase';
 if(run.phase==='push')return 'Подтвердить push';
 if(run.phase==='interrupted')return run.stopsAfterReconciliation?'Оставшиеся шаги отменены. Сверьте отправку.':run.buildIssue?.short??'Продолжить макрос';
 if(run.diagnosticsTaskID)return actionTitle(run);
 const step=run.restoringResource??(run.nodes[run.step]?stepName(run.nodes[run.step]):undefined);
 return step?`${step} · ${run.step+1}/${run.nodes.length}`:'Ход запуска';
}
function status(run:Run){
 if(run.phase==='failed')return run.failure??'Запуск остановлен';
 if(run.phase==='interrupted')return run.buildIssue?.cause??run.failure??'Макрос прерван. Его можно продолжить.';
 if(run.phase==='push'&&run.pushConfirmation?.remoteChanged)return 'Удалённая ветка изменилась. Сверьте SHA и подтвердите push заново.';
 const labels:Record<string,string>={conflict:'Конфликт rebase',push:'Требуется подтверждение push',accepted:'Jenkins принял запуск',completed:'Выполнено',cancelled:'Отменено'};
 return labels[run.phase]??currentStage(run);
}

const historyDate = new Intl.DateTimeFormat('ru-RU',{dateStyle:'short',timeStyle:'short'});
const historyLabels: Record<string,string> = {
 working:'В работе', conflict:'Конфликт', push:'Ожидает подтверждения', interrupted:'Прервано',
 accepted:'Jenkins принял запуск', completed:'Выполнено', failed:'Ошибка', cancelled:'Отменено'
};
const reviewOutcomes = {clean:'Замечаний нет',findings:'Есть замечания',failed:'Ошибка проверки'};
const diagnosticsLabels:Record<DiagnosticsArtifact,string> = {
 report:'Открыть отчёт',patch:'Открыть патч SwiftFormat',agentReview:'Открыть ИИ-ревью'
};

const stepLabels: Record<string,string> = {...historyLabels,pending:'Ожидает',unknown:'Исход неизвестен',conflict:'Конфликт rebase'};
const recoveryLabels: Record<RecoveryAction,string> = {
 continueRun:'Продолжить',checkPush:'Сверить SHA',checkJenkins:'Проверить запрос Jenkins',
 checkBuild:'Проверить сборку',retryBuild:'Повторить сборку',
 restoreBuildResource:'Восстановить ресурсы',checkBuildResource:'Проверить восстановление',
 checkProfileAction:'Проверить действие',retryProfileAction:'Повторить действие',retryAgentReview:'Повторить ИИ-ревью',
 checkSavedStep:'Проверить результат шага',retrySavedStep:'Повторить шаг'
};
const buildLabels: Record<string,string> = {...stepLabels,succeeded:'Сборка прошла',failed:'Ошибка сборки'};
const buildOutcomeLabels: Record<BuildIssue['outcome'],string> = {
 notStarted:'Сборка не началась',failed:'Сборка завершилась с ошибкой',resultUnavailable:'Результат сборки недоступен'
};
function canOpenBuild(build:BuildAttempt) {
 return build.exitCode!=null||build.issue?.outcome==='failed'||build.issue?.outcome==='resultUnavailable';
}

function jenkinsLink(value?:string, label='Открыть запуск Jenkins') {
 if(!value)return undefined;
 try{
  const url=new URL(value);
  if(url.protocol!=='https:'||url.username||url.password)return undefined;
  const link=element('a',label);
  link.href=url.href;link.target='_blank';link.rel='noopener noreferrer';
  return link;
 }catch{return undefined;}
}

function completedStages(run:Run) {
 const verified=run.stepResults?.[run.step]?.remoteOutcome==='completed'?1:0;
 return run.phase==='accepted'||run.phase==='completed' ? run.nodes.length : Math.min(run.step+verified,run.nodes.length);
}

/** Each marker reports a confirmed step or the state of the current step. */
function stageSegments(run:Run,withHelp=false) {
 const completed=completedStages(run);
 return run.nodes.map((node,index)=>{
  const segment=element('span','','macro-preview-stage');
  segment.dataset.state=index<completed?'done':index!==run.step?(run.stopsAfterReconciliation?'cancelled':'pending'):
   run.phase==='working'?'working':active(run)?'paused':run.phase==='failed'?'failed':
   run.phase==='cancelled'?'cancelled':'pending';
  if(withHelp)setTooltip(segment,stepName(node));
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
 private selectedHistoryID?:string;
 private highlighted?:string;
 private top=false;
 private search='';
 private scopeRevision=0;
 private request?:{scopeRevision:number};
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
    this.selectedHistoryID=undefined;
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
  if(this.request?.scopeRevision===this.scopeRevision)return;
  this.replace(state);
 }

 place(placement?:{wide:boolean;scope:string;checkout:string;branch:string}) {
  const previous=this.placement;
  this.placement=placement;
  if(previous?.scope!==placement?.scope){
   this.scopeRevision++;
   this.editing=false;this.picked=undefined;this.editPage=0;this.highlighted=undefined;this.search='';this.top=false;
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
   if(state.recoveryOnly){
    this.editing=false;
    if(this.catalog.open)this.catalog.close();
   }
   this.render();
   if(this.runOpen&&this.popup.matches(':popover-open'))this.runContents();
   else {
    const history=this.popup.querySelector<HTMLElement>('[data-macro-history]');
    if(history?.dataset.macroHistory)this.renderHistory(history,history.dataset.macroHistory);
    const preference=this.popup.querySelector<HTMLInputElement>('[data-macro-always-on]');
    if(preference)this.syncAlwaysOn(preference);
    this.syncReviewAvailability();
   }
   if(this.catalog.open)this.renderCatalog();
  }else{
   if(this.popup.matches(':popover-open'))this.popup.hidePopover();
   if(this.catalog.open)this.catalog.close();
  }
 }

 /** A reply only belongs to the placement that admitted it, including an A → B → A switch. */
 private async command(operation:string,fields:Record<string,unknown>={}) {
  if(this.request?.scopeRevision===this.scopeRevision)return;
  const request={scopeRevision:this.scopeRevision};
  this.request=request;
  try{
   const state=await this.send({operation,...fields,live:this.state?.live===true});
   if(request.scopeRevision===this.scopeRevision)this.replace(state);
  }catch(error){
   if(request.scopeRevision===this.scopeRevision)this.fail(error);
  }finally{
   if(this.request===request)this.request=undefined;
   if(request.scopeRevision===this.scopeRevision&&['launch','resolve','checkRebase','resume','confirmPush','cancel'].includes(operation))this.refreshRun();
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
   const open=this.control(action,'running',anchor=>this.openRun(anchor),action);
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
   const running=run&&(state.recoveryOnly||active(run))&&run.macroID===id;
   const title=entry?.title??(running?run.title:'Закреплённый макрос недоступен');
   const label=title+(running?' · '+currentStage(run):'');
   const tile=this.control(entry?.appearance.emoji??'⚡',id,anchor=>{
    if(this.editing){this.picked=id;this.render();}
    else if(running)this.openRun(anchor);
    else if(entry)this.activate(anchor,entry);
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
  if(!state.recoveryOnly&&visible.length<capacity){
   const add=this.control('+','add',()=>this.openCatalog(),'Добавить макрос');
   setTooltip(add,'Открыть каталог макросов для добавления');
   add.className='macro-preview-square macro-preview-add';
   this.grid.append(add);
  }
  const notice=state.message===state.checkoutBlocker?undefined:state.message;
  this.notice.hidden=!notice;
  this.notice.textContent=notice??'';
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
  const revision=this.scopeRevision;
  afterRetroPointerRelease(()=>{
   if(revision!==this.scopeRevision||this.popupAnchor!==anchor||this.host.hidden||panelIsHidden())return;
   const current=anchor.isConnected?anchor:this.findControl(anchor.dataset.macroFocus??'')??this.findControl('menu');
   if(!current)return;
   this.popupAnchor=current;
   if(!this.popup.matches(':popover-open'))this.popup.showPopover();
   this.position(this.popup,current);
   const target=this.popup.querySelector('[data-macro-confirm]')
    ?this.popup.querySelector<HTMLElement>('[data-macro-run-title]')
    :this.popup.querySelector<HTMLElement>('button,input');
   target?.focus({preventScroll:true});
  });
 }

 private openMenu(anchor:HTMLButtonElement) {
  if(this.state?.recoveryOnly){this.openRun(anchor);return;}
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
  if(this.state?.run)controls.push(button('История запусков',()=>this.openHistory(anchor,this.state!.run!.macroID)));
  this.openPopup(anchor,controls);
 }

 private openCatalog() {
  if(this.state?.recoveryOnly)return;
  this.renderCatalog();if(!this.catalog.open)this.catalog.showModal();
 }

 private renderCatalog() {
  const state=this.state!;
  const entries=state.entries.filter(item=>(!this.top||item.weekly>0)&&item.title.toLocaleLowerCase().includes(this.search.toLocaleLowerCase()));
  entries.sort((a,b)=>this.top?(b.weekly-a.weekly||b.stars-a.stars||a.id.localeCompare(b.id)):a.title.localeCompare(b.title));
  const visible=this.top?entries.slice(0,10):entries;
  const selected=visible.find(item=>item.id===this.highlighted)??visible[0];
  const wasSearch=this.catalog.contains(document.activeElement)&&(document.activeElement as HTMLElement).tagName==='INPUT';
  const focusedStar=this.catalog.contains(document.activeElement)?(document.activeElement as HTMLElement).dataset.macroCatalogStar:undefined;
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
   const pick=button('',()=>{
    this.highlighted=item.id;
    this.renderCatalog();
    if(matchMedia('(max-width:520px)').matches){
     this.catalog.querySelector<HTMLElement>('.macro-preview-catalog-detail h3')?.focus();
    }else{
     this.catalog.querySelector<HTMLElement>('[data-macro-catalog-item="'+CSS.escape(item.id)+'"]')?.focus({preventScroll:true});
    }
   });
   pick.className='quiet macro-preview-catalog-item';
   const caption=element('span','','macro-preview-catalog-caption');
   caption.append(element('strong',item.title),element('span',item.author,'macro-preview-catalog-author'));
   if(this.top)pick.append(element('span',String(index+1)));
   pick.append(mark,caption);
   if(this.top)pick.append(element('span','+'+item.weekly));
   pick.setAttribute('aria-label',item.title);
   pick.setAttribute('aria-pressed',String(selected?.id===item.id));
   pick.dataset.macroCatalogItem=item.id;
   row.onclick=event=>{if(event.target===row)pick.click();};
   row.append(pick,this.star(item,'row',selected?.id));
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
   button('История запусков',()=>{
    this.catalog.close();
    const anchor=this.findControl(selected.id)??this.findControl('menu');
    if(anchor)this.openHistory(anchor,selected.id);
   }),
   this.star(selected,'detail',selected.id));
   detail.append(title,element('p',selected.author+' · '+selected.weekly+' за 7 дней'),
    element('p',state.descriptions?.[selected.id]??selected.nodes.map(stepName).join(' → ')),actions,this.alwaysOn(selected.id));
   split.append(detail);
  }
  const heading=element('div','','macro-preview-header');
  heading.append(element('h2','Макросы'),element('span','','macro-preview-spacer'),close);
  this.catalog.replaceChildren(heading,element('p',state.live?'Локальный каталог профиля':'DemoApp · имитация каталога профиля'),filters,split);
  if(wasSearch)search.input.focus({preventScroll:true});
  if(focusedStar)this.catalog.querySelector<HTMLButtonElement>('[data-macro-catalog-star="'+CSS.escape(focusedStar)+'"]')?.focus({preventScroll:true});
 }

 private star(item:Entry,location:'row'|'detail',current?:string) {
  const node=button('',()=>{
   this.highlighted=current;
   void this.command('star',{macroID:item.id,starred:!item.starred});
  });
  node.classList.add('macro-preview-catalog-star');
  node.dataset.macroCatalogStar=location+':'+item.id;
  node.setAttribute('aria-label',(item.starred?'Снять звезду: ':'Поставить звезду: ')+item.title);
  const icon=element('span',item.starred?'★':'☆','macro-preview-catalog-star-icon');
  const count=element('span','','macro-preview-catalog-star-count');
  const reserved=element('span',String(item.starred?item.stars:item.stars+1));
  reserved.setAttribute('aria-hidden','true');
  count.append(reserved,element('span',String(item.stars)));
  node.append(icon,count);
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

 private needsDiagnosticsReview(item:Entry) {
  return item.nodes.some(node=>node.actionID&&this.state?.diagnosticsActionIDs?.includes(node.actionID));
 }

 private activate(anchor:HTMLButtonElement,item:Entry) {
  const state=this.state!;
  const needsInput=item.nodes.some(node=>node.askAtLaunch||node.step==='jenkins'||node.step==='buildIOS'&&!state.iosBuildPreset);
  if(!state.live||needsInput||this.needsDiagnosticsReview(item)||active(state.run)||state.checkoutBlocker){this.review(anchor,item);return;}
  void this.command('launch',{macroID:item.id,revision:item.revision,runID:crypto.randomUUID().toUpperCase()});
 }

 private review(anchor:HTMLButtonElement,item:Entry) {
  const state=this.state!,answers:Record<string,HTMLInputElement>={};
  const realCheckout=state.live||(state.profileBootstrap&&item.id==='preview-1');
  const needsBuild=item.nodes.some(node=>node.step==='buildIOS');
  const needsCheck=this.needsDiagnosticsReview(item);
  const branchCheck=item.nodes.some(node=>node.actionID&&state.reviewCheckActionIDs?.includes(node.actionID));
  const agentReview=item.nodes.some(node=>node.actionID&&state.agentReviewActionIDs?.includes(node.actionID));
  let diagnosticsConfirmationID:string|undefined;
  let checkReview:(()=>void)|undefined;
  this.runOpen=false;
  const elements:HTMLElement[]=[element('h3','Обзор запуска'),element('strong',item.title),
   element('p',realCheckout?(this.placement?this.placement.checkout+' · '+this.placement.branch:'Изолированная копия выбранного checkout'):state.checkout+' · '+state.branch),
   element('p',item.nodes.map(stepName).join(' → '))];
  if(needsCheck){
   const detail=element('p');detail.dataset.macroDiagnosticsReview='';
   detail.setAttribute('role','status');
   const base=branchCheck?field('База сравнения','origin/develop'):undefined;
   checkReview=()=>{
    diagnosticsConfirmationID=crypto.randomUUID().toUpperCase();
    detail.dataset.macroDiagnosticsReview=diagnosticsConfirmationID;
    this.syncReviewAvailability();
    void this.command('reviewDiagnostics',{macroID:item.id,diagnosticsConfirmationID,reviewBase:base?.input.value});
   };
   if(base){
    detail.dataset.macroBranchReview='';
    base.input.addEventListener('input',()=>{
     diagnosticsConfirmationID=undefined;
     detail.dataset.macroDiagnosticsReview='';
     this.syncReviewAvailability();
    });
    elements.push(base.host,button('Сверить базу',checkReview));
    if(agentReview)elements.push(element('p','После локальных проверок Codex получит Swift diff, связанный код и правила из Git. Отчёт появится в истории.'));
   }else elements.push(element('p','Платформы · iOS и tvOS'));
   elements.push(detail);
  }
  for(const node of item.nodes){
   if(node.step==='buildIOS'){
    const preset=element('p');
    preset.dataset.macroBuildPreset='';
    elements.push(preset);
   }else if(node.step==='rebase'&&state.live)elements.push(element('p','Rebase · '+(node.rebaseBase??'origin/develop')));
   else if(node.askAtLaunch){const input=field(stepName(node),node.value);answers[node.id]=input.input;elements.push(input.host);}
   else if(node.value)elements.push(element('p',stepName(node)+' · '+node.value));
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
  const launch=button('Запустить макрос',()=>void (async()=>{
   const runID=crypto.randomUUID().toUpperCase();
   await this.command('launch',{macroID:item.id,revision:item.revision,runID,conflict:conflict.checked,diagnosticsConfirmationID,
    answers:Object.fromEntries(Object.entries(answers).map(([id,input])=>[id,input.value]))});
   const current=this.state?.run;if(current?.id===runID)this.openRun(this.popupAnchor??anchor);
  })(),active(state.run)||needsBuild&&!state.iosBuildPreset,'primary');
  launch.dataset.macroLaunch='';
  if(needsBuild)launch.dataset.macroNeedsBuild='';
  const blocker=element('p',state.checkoutBlocker??'','macro-preview-checkout-blocker');
  blocker.dataset.macroCheckoutBlocker='';
  blocker.hidden=!state.checkoutBlocker;
  blocker.setAttribute('role','status');
  actions.append(launch,this.alwaysOn(item.id));
  elements.push(blocker,actions,button('Отмена',()=>this.popup.hidePopover()));
  this.openPopup(anchor,elements);
  this.syncReviewAvailability();
  checkReview?.();
 }

 private openRun(anchor:HTMLButtonElement) {
  this.runOpen=true;
  this.openPopup(anchor,this.runElements());
 }

 private openHistory(anchor:HTMLButtonElement,macroID:string) {
  this.runOpen=false;
  this.selectedHistoryID=undefined;
  this.openPopup(anchor,[this.historySection(macroID),button('Закрыть',()=>this.popup.hidePopover())]);
 }

 private syncReviewAvailability() {
  const launch=this.popup.querySelector<HTMLButtonElement>('[data-macro-launch]');
  const preset=this.state?.iosBuildPreset;
  const diagnostics=this.popup.querySelector<HTMLElement>('[data-macro-diagnostics-review]');
  const review=this.state?.diagnosticsReview;
  const reviewed=review&&review.id===diagnostics?.dataset.macroDiagnosticsReview?review:undefined;
  if(diagnostics){
   diagnostics.textContent=reviewed?.error??(reviewed?.tag?`Предыдущий релиз · ${reviewed.tag} · SHA ${reviewed.sha}`:
    reviewed?.baseSHA?`SHA ветки ${reviewed.sha} · SHA базы ${reviewed.baseSHA} · Общий предок ${reviewed.ancestor}`:
    diagnostics.hasAttribute('data-macro-branch-review')
     ?(diagnostics.dataset.macroDiagnosticsReview?'Сверяем ветку и базу…':'Сверьте новую базу перед запуском.')
     :'Проверяем ветку и предыдущий релиз…');
  }
  if(launch)launch.disabled=active(this.state?.run)||launch.hasAttribute('data-macro-needs-build')&&!preset||!!diagnostics&&!(reviewed?.tag||reviewed?.baseSHA);
  const build=this.popup.querySelector<HTMLElement>('[data-macro-build-preset]');
  if(build)build.textContent=preset?`${preset.scheme} · ${preset.configuration} · iOS Simulator`:'Сборка iOS не настроена в доверенном профиле.';
  const blocker=this.popup.querySelector<HTMLElement>('[data-macro-checkout-blocker]');
  if(blocker){
   const message=this.state?.checkoutBlocker??'';
   if(blocker.textContent!==message)blocker.textContent=message;
   blocker.hidden=!message;
  }
 }

 private runContents() {
  const focus=document.activeElement as HTMLElement|null;
  const label=this.popup.contains(focus)?focus?.textContent:undefined;
  const confirmationID=focus?.dataset.macroConfirmationID;
  this.popup.replaceChildren(...this.runElements());
  if(this.popupAnchor)this.position(this.popup,this.popupAnchor);
  if(label){
   const buttons=Array.from(this.popup.querySelectorAll('button'));
   (buttons.find(node=>node.textContent===label&&node.dataset.macroConfirmationID===confirmationID)
    ??this.popup.querySelector<HTMLElement>('[data-macro-run-title]'))?.focus({preventScroll:true});
  }
 }

 private runElements() {
  const state=this.state!,run=state.run;
  const header=element('div','','macro-preview-run-heading');
  const heading=element('h3',run?.title??'Ход запуска');
  heading.tabIndex=-1;
  heading.dataset.macroRunTitle='';
  const close=button('×',()=>this.popup.hidePopover(),false,'macro-preview-run-close');
  close.setAttribute('aria-label','Закрыть');
  setTooltip(close,'Закрыть');
  header.append(heading,close);
  if(!run)return [header];
  const stageStatus=element('p',status(run),'macro-preview-run-status');
  stageStatus.dataset.phase=run.phase;
  const contents:HTMLElement[]=[header,stageStatus];
  let primary:HTMLElement|undefined;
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
     element('p',handoff.checkoutPath,'mono'),copy,instructions);
    primary=button('Проверить rebase',()=>void this.command('checkRebase',{runID:run.id}),false,'primary');
    if(run.failure)contents.push(element('p',run.failure));
   }else{
    contents.push(element('p',handoff?'Выберите помощника для разрешения конфликта в копии ветки.':'Выберите помощника. В демо Mimic сам применит тестовое исправление.'));
    const agents=element('div','','macro-preview-action-row');
    for(const agent of Object.values(conflictAgents))agents.append(button(agent==='GLM'?'GLM · OpenCode':agent,
     ()=>void this.command('resolve',{runID:run.id,agent})));
    contents.push(agents);
   }
  }
  if(run.phase==='interrupted'&&run.buildIssue){
   contents.push(element('p',run.buildIssue.nextStep));
   const build=run.stepResults?.[run.step]?.builds?.at(-1);
   if(build&&canOpenBuild(build))contents.push(this.buildLink(run.id,build.id));
  }
  for(const control of this.recoveryControls(run)){
   if(control.matches('button.primary'))primary=control;
   else contents.push(control);
  }
  const link=jenkinsLink(run.acceptedURL??(run.phase==='accepted'&&!run.live?'https://jenkins.example.invalid/job/ios-ui-tests/42/':undefined));
  if(link)contents.push(link);
  if(run.phase==='working'&&run.diagnosticsTaskID)contents.push(this.diagnosticsOutput(run.id,run.diagnosticsTaskID,[]));
  else{
   const attempt=run.stepResults?.[run.step]?.profileActions?.at(-1);
   if(attempt?.diagnosticsArtifacts){
    if(attempt.reviewOutcome)contents.push(element('p',attempt.message));
    contents.push(this.diagnosticsOutput(run.id,attempt.id,attempt.diagnosticsArtifacts));
   }
  }
  const footer=element('div','','macro-preview-run-footer');
  const secondary=element('div','','macro-preview-run-secondary');
  const history=button('История',()=>{
   if(this.popupAnchor)this.openHistory(this.popupAnchor,run.macroID);
  });
  history.setAttribute('aria-label','История запусков');
  secondary.append(history);
  if(active(run)&&!run.stopsAfterReconciliation){
   const cancel=button('Отменить',()=>void this.command('cancel',{runID:run.id}));
   cancel.setAttribute('aria-label','Отменить макрос');
   secondary.append(cancel);
  }
  if(primary)footer.append(primary);
  footer.append(secondary);
  contents.push(footer);
  return contents;
 }

 private recoveryControls(run:Run, history=false) {
  const controls:HTMLElement[]=[];
  const confirmation=run.pushConfirmation;
  if(run.phase==='push'&&confirmation){
   const confirm=button('Подтвердить push',()=>void this.command('confirmPush',{
    runID:run.id,confirmationID:confirmation.id,oldSHA:confirmation.oldSHA,newSHA:confirmation.newSHA
   }),false,'primary');
   confirm.dataset.macroConfirm='';
   confirm.dataset.macroConfirmationID=confirmation.id;
   // A fresh approval must be reached explicitly, including after a keyboard SHA check.
   if(history)confirm.dataset.macroHistoryFocus=run.id+':confirm:'+confirmation.id;
   controls.push(element('p',(confirmation.remote??'Тестовый origin')+' · '+(run.branch??this.state!.branch)),
    element('p',confirmation.oldSHA?'Удалённый SHA '+confirmation.oldSHA:'Новая удалённая ветка','mono'),
    element('p','Локальный SHA '+confirmation.newSHA,'mono'),confirm);
  }
  if(run.phase==='interrupted'){
   const action=this.state?.recoveryAction;
   if(action||!history){
    const label=action==='restoreBuildResource'&&run.buildIssue?.resourceName
     ?'Восстановить '+run.buildIssue.resourceName:action?recoveryLabels[action]:'Продолжить';
    const profileActionAttemptID=this.state?.profileActionAttemptID;
    const resume=button(label,()=>void this.command('resume',{runID:run.id,profileActionAttemptID}),false,'primary');
    if(history)resume.dataset.macroHistoryFocus=run.id+':recovery:'+action;
    controls.push(resume);
   }
  }
  return controls;
 }

 private historySection(macroID:string) {
  const section=element('section','','macro-preview-history');
  section.dataset.macroHistory=macroID;
  this.renderHistory(section,macroID);
  return section;
 }

 private renderHistory(section:HTMLElement,macroID:string) {
  const state=this.state!;
  const items=state.history?.filter(item=>item.macroID===macroID)??[];
  const current=state.run?.id===this.selectedHistoryID?state.run:undefined;
  const signature=JSON.stringify([items,state.historyNotice,this.selectedHistoryID,current,state.recoveryAction,state.profileActionAttemptID]);
  if(section.dataset.historySignature===signature)return;
  section.dataset.historySignature=signature;
  const focus=document.activeElement as HTMLElement|null;
  const historyFocus=section.contains(focus)?focus?.dataset.macroHistoryFocus:undefined;
  const contents:HTMLElement[]=[element('h4','Недавние запуски')];
  if(state.historyNotice)contents.push(element('p',state.historyNotice));
  if(items.length){
   const list=element('ul','','macro-preview-history-list');
   for(const item of items){
    const row=element('li');
    const currentStep=item.steps?.[Math.min(item.completedStages,item.totalStages-1)];
    const attempt=item.phase!=='working'&&item.phase!=='cancelled'?currentStep?.result?.profileActions?.at(-1):undefined;
    const reviewTitle=attempt?.agentReviewFailed===true?'ИИ-ревью не завершено':attempt?.agentReviewFailed===false?'ИИ-ревью готово':
     attempt?.reviewOutcome?reviewOutcomes[attempt.reviewOutcome]:undefined;
    const summary=[reviewTitle??historyLabels[item.phase],
     !reviewTitle&&(currentStep?stepName(currentStep):item.step&&stepNames[item.step]),item.completedStages+' из '+item.totalStages];
    const expanded=this.selectedHistoryID===item.id;
    const trigger=button(summary.filter(Boolean).join(' · '),()=>{
     this.selectedHistoryID=expanded?undefined:item.id;
     this.renderHistory(section,macroID);
     if(this.popupAnchor)this.position(this.popup,this.popupAnchor);
    },false,'macro-preview-history-toggle');
    trigger.setAttribute('aria-expanded',String(expanded));
    trigger.dataset.macroHistoryFocus=item.id+':row';
    row.append(trigger);
    if(item.startedAt!==undefined)row.append(element('p',historyDate.format(item.startedAt*1000),'macro-preview-history-meta'));
    if(item.branch)row.append(element('p',item.branch,'macro-preview-history-meta'));
    if(expanded)row.append(this.historyDetails(item,current));
    list.append(row);
   }
   contents.push(list);
  }else if(!state.historyNotice)contents.push(element('p','Пока нет записей','macro-preview-history-meta'));
  section.replaceChildren(...contents);
  if(historyFocus)this.restoreHistoryFocus(historyFocus);
 }

 private restoreHistoryFocus(key:string) {
  const controls=Array.from(this.popup.querySelectorAll<HTMLElement>('[data-macro-history-focus]'));
  const previous=controls.find(control=>control.dataset.macroHistoryFocus===key);
  if(previous)previous.focus({preventScroll:true});
  else controls.find(control=>control.dataset.macroHistoryFocus===key.split(':')[0]+':row')?.focus();
 }

 private historyDetails(item:HistoryItem,current?:Run) {
  const details=element('div','','macro-preview-history-details');
  if(item.revision!==undefined)details.append(element('p','Ревизия макроса '+item.revision,'macro-preview-history-meta'));
  if(item.steps){
   const steps=element('ol','','macro-preview-history-steps');
   for(const [index,step] of item.steps.entries()){
    const row=element('li');
    const issue=step.result?.buildIssue;
    const label=issue?buildOutcomeLabels[issue.outcome]:step.step==='jenkins'&&step.status==='completed'?'Jenkins принял запуск':stepLabels[step.status];
    row.append(element('p',stepName(step)+' · '+(label??step.status)));
    if(step.result?.sha)row.append(this.historySHA('SHA',step.result.sha));
    if(step.result?.previousSHA!==undefined)row.append(step.result.previousSHA?this.historySHA('Предыдущий SHA',step.result.previousSHA):element('p','Новая удалённая ветка','macro-preview-history-meta'));
    const cause=issue?.cause??step.result?.message;
    if(cause)row.append(element('p',cause,'macro-preview-history-meta'));
    for(const attempt of step.result?.profileActions??[]){
     row.append(element('p',attempt.message,'macro-preview-history-meta'));
     if(attempt.diagnosticsArtifacts){
      row.append(this.diagnosticsOutput(item.id,attempt.id,attempt.diagnosticsArtifacts,!step.result?.extended?.length));
      if(step.step==='mergeRequestSummary'&&attempt.diagnosticsArtifacts.includes('report')){
       row.append(button('Скопировать сводку',()=>void this.command('copyMacroReport',{runID:item.id,profileActionAttemptID:attempt.id})));
      }
     }
    }
    for(const build of step.result?.builds??[]){
     const outcome=build.issue?buildOutcomeLabels[build.issue.outcome]:
      build.status==='failed'&&(build.exitCode??0)>0?buildOutcomeLabels.failed:buildLabels[build.status]??build.status;
     row.append(element('p',build.exitCode==null?outcome:`${outcome} · код выхода ${build.exitCode}`,'macro-preview-history-meta'));
     const message=build.issue?.cause??build.message;
     if(message)row.append(element('p',message,'macro-preview-history-meta'));
     if(canOpenBuild(build))row.append(this.buildLink(item.id,build.id));
    }
    for(const recovery of step.result?.resourceRecoveries??[]){
     row.append(element('p','Восстановление '+recovery.name,'macro-preview-history-meta'),
      element('p',recovery.message,'macro-preview-history-meta'));
    }
    const link=jenkinsLink(step.result?.jenkinsURL);
    if(link){link.dataset.macroHistoryFocus=item.id+':ci'+index;row.append(link);}
    for(const attempt of step.result?.extended??[]){
     const resultLink=jenkinsLink(attempt.url,'Открыть результат CI');
     if(resultLink){resultLink.dataset.macroHistoryFocus=item.id+':ci:'+attempt.id;row.append(resultLink);}
    }
    steps.append(row);
   }
   details.append(steps);
  }else details.append(element('p','Для этого запуска сохранены общий статус и последний шаг.'));
  const link=jenkinsLink(item.jenkinsURL);
  if(link&&!item.steps?.some(step=>step.result?.jenkinsURL===item.jenkinsURL)){
   link.dataset.macroHistoryFocus=item.id+':ci';details.append(link);
  }
  if(current){
   const controls=this.recoveryControls(current,true);
   details.append(...controls);
  }
  return details;
 }

 private diagnosticsOutput(runID:string,profileActionAttemptID:string,artifacts:DiagnosticsArtifact[],showsLog=true) {
  const actions=element('div','','macro-preview-action-row');
  for(const diagnosticsArtifact of artifacts)actions.append(button(diagnosticsLabels[diagnosticsArtifact],
   ()=>void this.command('openDiagnosticsArtifact',{runID,profileActionAttemptID,diagnosticsArtifact})));
  if(showsLog)actions.append(button('Лог',()=>void this.command('openDiagnosticsLog',{runID,profileActionAttemptID})));
  return actions;
 }

 private buildLink(runID:string,buildID:string) {
  const open=button('Открыть сборку в Mimic',()=>void this.command('openBuild',{runID,buildID}));
  open.dataset.macroHistoryFocus=runID+':build'+buildID;
  return open;
 }

 private historySHA(label:string,sha:string) {
  const value=element('p',label+' '+sha.slice(0,12),'macro-preview-history-meta');
  setTooltip(value,sha);
  return value;
 }

 private alwaysOn(macroID:string){
  const input=element('input');
  input.type='checkbox';
  input.setAttribute('role','switch');
  input.dataset.macroAlwaysOn=macroID;
  this.syncAlwaysOn(input);
  input.onchange=()=>void this.command('alwaysOn',{macroID,alwaysOn:input.checked}).finally(()=>this.syncAlwaysOn(input));
  const label=element('label','Всегда сверху','macro-preview-always-on');
  label.prepend(input);
  return label;
 }

 private syncAlwaysOn(input:HTMLInputElement) {
  input.checked=this.state?.alwaysOnMacroIDs?.includes(input.dataset.macroAlwaysOn??'')===true;
 }
}
