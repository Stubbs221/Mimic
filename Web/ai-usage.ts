//
//  ai-usage.ts
//  Mimic Web
//
//  Created by Василий Маслов on 17.11.2026.
import {button,element} from './ui-kit';

type ProviderID='codex'|'claude'|'glm';
type Period='session'|'weekly';
type Point={date:number;tokens:number};
type UsageWindow={
 period:Period;fraction:number;percent:number;reset:string;resetDetail:string;forecast:string;
 tone:'normal'|'warning'|'error'|'muted';stale:boolean;tick:number|null;symbol:string|null;
};
type Provider={
 id:ProviderID;name:string;percentage:string;plan:string;updated:string|null;retry:string|null;
 emptyStatus:string;status:string|null;error:string|null;refreshing:boolean;windows:UsageWindow[];
 dashboard:boolean;showsTrend:boolean;points:Point[];today:number|null;
};
export type AIUsageSnapshot={activeProvider:ProviderID;providers:Provider[]};
type Translate=(key:string)=>string;
const compactNumber=new Intl.NumberFormat('ru',{notation:'compact',maximumFractionDigits:1});
const exactNumber=new Intl.NumberFormat('ru');
const day=new Intl.DateTimeFormat('ru',{day:'numeric',month:'short'});
const exactDay=new Intl.DateTimeFormat('ru',{dateStyle:'medium'});
const dashboardURL='https://z.ai/manage-apikey/coding-plan/personal/usage';
const periods:Period[]=['session','weekly'];

// MARK: - Usage cards
/** Uses the native owner's measured balance and forecast; a panel refresh never calculates pace locally. */
export class AIUsageCard {
 private previous='';
 private active?:ProviderID;
 private readonly disclosed=new Set<ProviderID>();
 private pending=false;
 private refreshFailure=false;
 private host?:HTMLElement;
 private snapshot?:AIUsageSnapshot;
 private mode:'mini'|'full'|'extended'='mini';

 constructor(private readonly t:Translate,
             private readonly refresh:(providers:ProviderID[],manual:boolean)=>Promise<void>,
             private readonly link:(label:string,url:string)=>HTMLAnchorElement|null){}

 update(host:HTMLElement,snapshot:AIUsageSnapshot|undefined,mode:'mini'|'full'|'extended'){
  this.host=host;
  this.snapshot=snapshot;
  this.mode=mode;
  this.draw();
 }

 private draw(){
  const host=this.host;
  if(!host)return;
  const state=this.snapshot;
  if(this.active!==state?.activeProvider){
   this.disclosed.clear();
   this.active=state?.activeProvider;
   if(this.active)this.disclosed.add(this.active);
  }
  const signature=JSON.stringify([state,this.mode,[...this.disclosed],this.pending,this.refreshFailure]);
  if(host.dataset.aiUsage===signature&&this.previous===signature)return;
  this.previous=signature;
  host.dataset.aiUsage=signature;
  const focus=host.contains(document.activeElement)?(document.activeElement as HTMLElement).dataset.usageControl:undefined;
  if(!state){host.replaceChildren(element('p',this.t('usage.unavailable'),'usage-muted'));return;}
  const providers=[...state.providers].sort((a,b)=>Number(b.id===this.active)-Number(a.id===this.active));
  const content=element('div','','usage-card');
  content.dataset.size=this.mode;
  if(this.mode==='extended'){
   for(const provider of providers)content.append(this.expandedProvider(provider));
   const actions=element('div','','usage-refresh-row');
   const updating=this.pending||providers.some(provider=>provider.refreshing);
   const refresh=button(this.t(updating?'usage.refreshing':'usage.refresh'),()=>void this.refreshSelected(),updating||!this.disclosed.size);
   refresh.dataset.usageControl='refresh';
   actions.append(refresh);
   if(this.refreshFailure)actions.append(this.status(this.t('usage.compact.errorState')));
   content.append(actions);
  }else{
   for(const provider of providers.slice(0,this.mode==='full'?2:1))content.append(this.compactProvider(provider));
  }
  host.replaceChildren(content);
  if(focus)host.querySelector<HTMLElement>(`[data-usage-control="${focus}"]`)?.focus({preventScroll:true});
 }

 private async refreshSelected(){
  if(this.pending||!this.disclosed.size)return;
  this.pending=true;
  this.refreshFailure=false;
  this.draw();
  try{await this.refresh([...this.disclosed],true);}
  catch{this.refreshFailure=true;}
  finally{this.pending=false;this.draw();}
 }

 private status(label:string){
  const status=element('span',label,'usage-muted');
  status.setAttribute('role','status');
  return status;
 }

 private compactProvider(provider:Provider){
  const column=element('div','','usage-provider');
  column.dataset.provider=provider.id;
  const heading=element('div','','usage-provider-heading usage-muted');
  heading.append(element('span',provider.name));
  if(provider.status)heading.append(this.status(provider.status));
  column.append(heading);
  const measurements=element('div','','usage-measurements');
  if(provider.showsTrend){
   const trend=element('div','','usage-trend');
   const today=provider.today===null?'—':compactNumber.format(provider.today);
   trend.append(element('span',this.t('usage.todayTokens').replace('{value}',today),'usage-muted'),this.trend(provider));
   measurements.append(trend);
  }
  if(!provider.windows.length)measurements.append(this.status(provider.emptyStatus));
  for(const window of provider.windows)measurements.append(this.window(provider,window.period,window,true));
  column.append(measurements);
  return column;
 }

 private expandedProvider(provider:Provider){
  const section=element('section','','usage-provider usage-expanded-provider');
  section.dataset.provider=provider.id;
  const isOpen=this.disclosed.has(provider.id);
  const toggle=button('',()=>{
   if(this.disclosed.has(provider.id))this.disclosed.delete(provider.id);
   else {
    this.disclosed.add(provider.id);
    void this.refresh([provider.id],false).catch(()=>{this.refreshFailure=true;this.draw();});
   }
   this.draw();
  },false,'usage-provider-toggle');
  toggle.dataset.usageControl=provider.id;
  toggle.setAttribute('aria-expanded',String(isOpen));
  toggle.append(element('strong',provider.name));
  if(provider.id===this.active)toggle.append(element('span',this.t('usage.lastUsed'),'usage-last-used usage-muted'));
  const total=element('span',provider.percentage,'usage-provider-total usage-muted');
  const caret=element('span',isOpen?'⌃':'⌄');caret.setAttribute('aria-hidden','true');
  total.append(caret);toggle.append(total);section.append(toggle);
  if(!isOpen)return section;
  const body=element('div','','usage-provider-body');
  body.append(element('span',provider.plan,'usage-muted'));
  for(const period of periods)body.append(this.window(provider,period,provider.windows.find(window=>window.period===period),false));
  const trend=element('div','','usage-expanded-trend');
  trend.append(element('strong',this.t('usage.trend')),this.trend(provider));body.append(trend);
  if(provider.refreshing)body.append(this.status(this.t('usage.refreshing')));
  else if(provider.error){
   body.append(this.status(provider.error));
   if(provider.retry)body.append(element('span',provider.retry,'usage-muted'));
  }
  const dashboard=provider.dashboard?this.link(this.t('usage.dashboard'),dashboardURL):null;
  if(dashboard)body.append(dashboard);
  if(provider.updated)body.append(element('span',provider.updated,'usage-muted'));
  section.append(body);
  return section;
 }

 private window(provider:Provider,period:Period,window:UsageWindow|undefined,compact:boolean){
  const group=element('div','','usage-window');
  const title=this.t('usage.period.'+period);
  const remaining=window?`${window.percent}% ${this.t('usage.remaining')}`:this.t('usage.unavailable');
  const label=title+' · '+remaining;
  const heading=element('div','','usage-window-heading');
  heading.append(element(compact?'span':'strong',compact?label:title));
  if(window?.symbol){
   if(!compact)heading.append(element('span',window.forecast,'usage-window-forecast usage-muted'));
   const symbol=element('span','','usage-warning');
   symbol.dataset.symbol=window.symbol;
   symbol.dataset.tone=window.tone;
   symbol.setAttribute('aria-hidden','true');
   heading.append(symbol);
  }
  const track=element('span','','usage-track');
  if(window){
   const balance=element('span','','usage-balance');
   balance.dataset.tone=window.tone;
   track.style.setProperty('--usage-fraction',String(window.fraction));
   track.append(balance);
   if(window.tick!==null){
    const marker=element('span','','usage-tick');
    marker.style.setProperty('--usage-marker',String(window.tick));
    track.append(marker);
   }
  }

  group.append(heading);
  if(window){
   const details=button('',()=>popup.toggle(),false,'usage-meter-button');
   details.dataset.usageControl=provider.id+'-'+period;
   details.setAttribute('aria-label',label+' · '+this.t('usage.pace'));
   details.setAttribute('aria-description',[window.forecast,window.resetDetail,window.tick===null?'':this.t('usage.paceMarker')].filter(Boolean).join(' · '));
   details.append(track);
   const help=element('div','','usage-help');
   help.append(element('strong',label),element('span',window.forecast,'usage-muted'),element('span',compact?window.reset:window.resetDetail,'usage-muted'));
   if(window.tick!==null)help.append(element('span',this.t('usage.paceMarker'),'usage-muted'));
   const popup=new UsagePopup(details,help,label);
   group.append(details,help);
  }else{
   track.setAttribute('aria-hidden','true');group.append(track);
  }
  const footer=element('div','','usage-window-footer');
  if(!compact)footer.append(element('span',remaining));
  if(window)footer.append(element('span',compact?window.reset:window.resetDetail,'usage-muted'));
  if(footer.childElementCount)group.append(footer);
  if(window?.stale&&!compact)group.append(this.status(this.t('usage.stale')));
  return group;
 }

 private trend(provider:Provider){
  if(!provider.points.length)return element('span',this.t('usage.unavailable'),'usage-muted');
  const host=element('div','','usage-trend-host');
  const chart=button('',()=>popup.toggle(),false,'usage-trend-trigger');
  chart.dataset.usageControl=provider.id+'-trend';
  chart.setAttribute('aria-label',this.t('usage.trend.open')+' · '+provider.name);
  chart.append(plot(provider.points,18,0.18));
  const detail=element('div','','usage-detail');
  const header=element('div','','usage-detail-head');
  const readout=element('span','','usage-muted');
  readout.setAttribute('aria-live','polite');
  header.append(element('strong',this.t('usage.trend')),readout);
  const graph=plot(provider.points,76,0.06);
  graph.tabIndex=0;
  graph.setAttribute('aria-label',this.t('usage.trend')+' · '+provider.name);
  const dates=element('div','','usage-axis usage-muted');
  dates.append(element('span',day.format(provider.points[0].date)),element('span',day.format(provider.points[provider.points.length-1].date)));
  detail.append(header,graph,dates,element('p',this.t('usage.source.'+provider.id),'usage-source usage-muted'));
  const peak=provider.points.reduce((best,point,i)=>point.tokens>=provider.points[best].tokens?i:best,0);
  const select=(index:number|null)=>{
   const point=provider.points[index??peak];
   readout.textContent=day.format(point.date)+' · '+compactNumber.format(point.tokens)+' '+this.t('usage.tokens.short');
   readout.setAttribute('aria-label',exactDay.format(point.date)+' · '+exactNumber.format(point.tokens)+' '+this.t('usage.tokens'));
   Array.from(graph.children).forEach((column,i)=>column.classList.toggle('unselected',index!==null&&index!==i));
   graph.setAttribute('aria-label',readout.getAttribute('aria-label')!);
  };
  let index:number|null=null;
  select(index);
  Array.from(graph.children).forEach((column,i)=>column.addEventListener('pointerenter',()=>{index=i;select(index);}));
  graph.addEventListener('pointerleave',()=>{index=null;select(index);});
  graph.addEventListener('keydown',event=>{
   if(!['ArrowLeft','ArrowRight','Home','End'].includes(event.key))return;
   event.preventDefault();event.stopPropagation();
   const last=provider.points.length-1;
   if(event.key==='Home')index=0;
   else if(event.key==='End')index=last;
   else index=Math.max(0,Math.min(last,(index??peak)+(event.key==='ArrowLeft'?-1:1)));
   select(index);
  });
  const popup=new UsagePopup(chart,detail,this.t('usage.trend'),graph);
  popup.enablePointerPreview();
  host.append(chart,detail);
  return host;
 }
}

function plot(points:Point[],height:number,floor:number){
 const graph=element('div','','usage-plot');
 graph.style.height=height+'px';
 const peak=Math.max(1,...points.map(point=>point.tokens));
 for(const point of points){
  const column=element('span','','usage-chart-column');
  const bar=element('span','','usage-bar');
  column.setAttribute('aria-hidden','true');
  bar.style.height=(point.tokens>0?height*Math.max(floor,point.tokens/peak):2)+'px';
  column.append(bar);graph.append(column);
 }
 return graph;
}

// MARK: - Attached detail
/** Pointer inspection leaves focus alone. Explicit opening gives the chart keyboard focus. */
class UsagePopup {
 private pinned=false;
 private hoverTimer?:ReturnType<typeof setTimeout>;
 constructor(private readonly anchor:HTMLButtonElement,private readonly panel:HTMLElement,label:string,
             private readonly focusTarget:HTMLElement=panel){
  panel.popover='auto';
  panel.tabIndex=-1;
  panel.setAttribute('role','dialog');
  panel.setAttribute('aria-label',label);
  anchor.setAttribute('aria-haspopup','dialog');
  anchor.setAttribute('aria-expanded','false');
  const escape=(event:KeyboardEvent)=>{
   if(event.key!=='Escape'||!panel.matches(':popover-open'))return;
   event.stopPropagation();
   event.preventDefault();
   this.close();
  };
  panel.addEventListener('keydown',escape);
  anchor.addEventListener('keydown',escape);
  panel.addEventListener('toggle',()=>{
   const open=panel.matches(':popover-open');
   anchor.setAttribute('aria-expanded',String(open));
   if(!open)this.pinned=false;
  });
 }

 toggle(){
  if(this.pinned){this.close();return;}
  this.pinned=true;
  this.show();
  this.focusTarget.focus({preventScroll:true});
 }

 enablePointerPreview(){
  this.anchor.addEventListener('pointerenter',event=>{
   if(event.pointerType!=='mouse')return;
   clearTimeout(this.hoverTimer);
   this.hoverTimer=setTimeout(()=>this.show(),400);
  });
  const leave=()=>{
   clearTimeout(this.hoverTimer);
   this.hoverTimer=setTimeout(()=>{if(!this.pinned)this.close();},180);
  };
  this.anchor.addEventListener('pointerleave',leave);
  this.panel.addEventListener('pointerenter',()=>clearTimeout(this.hoverTimer));
  this.panel.addEventListener('pointerleave',leave);
 }

 private show(){
  if(!this.anchor.isConnected||this.anchor.closest('[hidden],[inert]')||this.panel.matches(':popover-open'))return;
  const anchor=this.anchor.getBoundingClientRect();
  this.panel.showPopover();
  const {width,height}=this.panel.getBoundingClientRect();
  const below=anchor.bottom+6;
  this.panel.style.left=Math.max(8,Math.min(anchor.left,innerWidth-width-8))+'px';
  this.panel.style.top=(below+height<=innerHeight-8?below:Math.max(8,anchor.top-height-6))+'px';
  this.anchor.setAttribute('aria-expanded','true');
 }

 private close(){
  if(!this.panel.matches(':popover-open'))return;
  const returnFocus=this.pinned&&this.panel.contains(document.activeElement);
  this.panel.hidePopover();
  if(returnFocus)this.anchor.focus({preventScroll:true});
 }
}
