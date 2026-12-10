// Created by Василий Маслов on 07.10.2026.
import {panelIsHidden} from './panel-visibility';
import {DragPreview,type Block,type Layout} from './layout';
import {DragGesture,DropGeometry,scrollSpeed,type Cell,type Point} from './drag-gesture';

type Session={block:Block;node:HTMLElement;pointer:number;gesture:DragGesture;origin:Layout;
 x:number;y:number;grab:Point;anchor:Point;editing:boolean;sourceSize:'mini'|'full';geometry:DropGeometry|null;
 frame:number;lastTick:number;lastHit:{point:Point;visible:boolean}|null;morph:Animation|null;preview:DragPreview;placeholder:Cell|null};
type Options={grid:HTMLElement;toolbar:HTMLElement;nodes:Map<Block,{node:HTMLElement}>;
 getLayout:()=>Layout;editing:()=>boolean;blocked:()=>boolean;render:()=>void;
 animate:(mutation:()=>void)=>void;commit:(next:Layout,origin:Layout,editing:boolean)=>Promise<void>};

/** All nested controls share the same exclusion for surface clicks and drag presses. */
export function isBlockControl(target:HTMLElement){
 return !!target.closest('button,input,select,textarea,a,summary,[contenteditable],[role=button],[role=link],.terminal-host,.bootstrap-terminal-idle,.sim-viewport,.simulator-image,.placement-menu');
}

/** Owns one pointer and one layout transaction. Frames come from layout, never presentation transforms. */
export class CardDragController {
 session:Session|null=null;
 layout:Layout|null=null;
 saving=false;
 private suppressClick=false;
 private readonly guides=document.createElement('div');
 private readonly placeholder=document.createElement('div');

 constructor(private readonly options:Options){
  this.guides.className='drag-guides';this.guides.hidden=true;this.guides.setAttribute('aria-hidden','true');
  this.placeholder.className='drag-placeholder';this.guides.append(this.placeholder);options.grid.append(this.guides);
  // A new physical press always clears stale suppression left by Escape or a cancelled capture.
  window.addEventListener('pointerdown',()=>{this.suppressClick=false;},true);
  window.addEventListener('click',event=>{if(this.suppressClick&&event.detail!==0){this.suppressClick=false;event.preventDefault();event.stopImmediatePropagation();}},true);
  window.addEventListener('pointermove',event=>{
   const s=this.session;if(!s||event.pointerId!==s.pointer)return;
   s.x=event.clientX;s.y=event.clientY;
   if(s.gesture.move({x:s.x,y:s.y}))this.activate(s);
  });
  window.addEventListener('pointerup',event=>{
   const s=this.session;if(!s||event.pointerId!==s.pointer)return;
   s.x=event.clientX;s.y=event.clientY;
   if(s.gesture.phase==='dragging'){
    // Pointer-up can arrive before the animation frame for the last movement.
    this.update();void this.finish(s);
   }else this.release(s);
  });
  window.addEventListener('pointercancel',event=>{if(event.pointerId===this.session?.pointer)this.cancel();});
  options.grid.addEventListener('lostpointercapture',event=>{if(event.pointerId===this.session?.pointer)this.cancel();});
  window.addEventListener('blur',()=>this.cancel());window.addEventListener('pagehide',()=>this.cancel());
  window.addEventListener('resize',()=>this.cancel());
  document.addEventListener('visibilitychange',()=>{if(panelIsHidden())this.cancel();});
 }

 start(event:PointerEvent,block:Block){
  const hit=event.target as HTMLElement;
  if(event.button!==0||this.session||this.saving||this.options.blocked()||
   (!hit.closest('.block-title,.drag-handle')&&isBlockControl(hit))||!this.options.getLayout().rows.some(r=>r.slots.includes(block)))return;
  const node=this.options.nodes.get(block)!.node,rect=this.box(node),gesture=new DragGesture();
  gesture.press({x:event.clientX,y:event.clientY});
  const origin=structuredClone(this.options.getLayout());
  const sourceRow=origin.rows.find(row=>row.slots.includes(block))!;
  const s:Session={block,node,pointer:event.pointerId,gesture,origin,
   x:event.clientX,y:event.clientY,grab:{x:event.clientX-rect.x,y:event.clientY-rect.y},anchor:{x:0,y:0},
   editing:this.options.editing(),sourceSize:sourceRow.slots.length===1?'full':'mini',
   geometry:null,frame:0,lastTick:0,lastHit:null,morph:null,preview:new DragPreview(origin,block),placeholder:null};
  this.session=s;this.options.toolbar.inert=true;
 }

 cancel(){
  const s=this.session;if(!s)return;
  this.suppressClick=true;
  if(s.gesture.phase==='dragging')this.settle(s,()=>{});else this.release(s);
 }

 private box(node:HTMLElement){const grid=this.options.grid.getBoundingClientRect();return{x:grid.x+node.offsetLeft,y:grid.y+node.offsetTop,width:node.offsetWidth,height:node.offsetHeight};}
 private cells():Cell[]{
  const layout=this.layout!;
  return layout.rows.flatMap(row=>row.slots.flatMap((block,slot)=>{
   const node=block?this.options.nodes.get(block)?.node:this.options.grid.querySelector<HTMLElement>(`.empty-slot[data-row="${row.id}"][data-slot="${slot}"]`);
   if(!node||node.hidden)return[];
   return[{row:row.id,slot,x:node.offsetLeft,y:node.offsetTop,width:node.offsetWidth,height:node.offsetHeight}];
  }));
 }
 private activate(s:Session){
  if(this.session!==s)return;
  this.suppressClick=true;this.layout=s.preview.origin;this.options.grid.classList.add('drag-active');s.node.classList.add('dragging');s.node.dataset.dragActive='true';
  // Render the collapsed original layout once, including empty halves, before measuring targets.
  this.options.render();
  const rect=this.box(s.node);
  s.geometry=new DropGeometry(s.origin.rows,this.cells(),this.options.grid.clientWidth);
  s.grab={x:Math.max(0,Math.min(s.grab.x,rect.width)),y:Math.max(0,Math.min(s.grab.y,rect.height-16))};
  s.anchor={x:s.grab.x/rect.width,y:s.grab.y/rect.height};
  try{this.options.grid.setPointerCapture(s.pointer);}catch{this.cancel();return;}
  this.placeholder.hidden=true;this.guides.hidden=false;this.update();s.lastTick=performance.now();
  s.frame=requestAnimationFrame(time=>this.tick(time));
 }
 private moveSource(s:Session){
  const rect=this.box(s.node);s.grab={x:s.anchor.x*rect.width,y:s.anchor.y*rect.height};
  s.node.style.transformOrigin=`${s.grab.x}px ${s.grab.y}px`;
  s.node.style.translate=`${s.x-s.grab.x-rect.x}px ${s.y-s.grab.y-rect.y}px`;
 }
 private morph(s:Session,before:DOMRect){
  s.morph?.cancel();s.morph=null;
  if(document.documentElement.dataset.retro==='true'||matchMedia('(prefers-reduced-motion: reduce)').matches)return;
  const rect=s.node.getBoundingClientRect();if(Math.abs(before.width-rect.width)+Math.abs(before.height-rect.height)<1)return;
  const style=getComputedStyle(s.node);
  s.morph=s.node.animate([{transform:`scale(${before.width/Math.max(1,rect.width)},${before.height/Math.max(1,rect.height)})`},{transform:'scale(1,1)'}],
   {duration:parseFloat(style.getPropertyValue('--motion-drag-geometry')),easing:style.getPropertyValue('--motion-geometry-ease').trim()});
 }

 private update(){
  const s=this.session;
  if(!s||s.gesture.phase!=='dragging'||!s.geometry)return;
  const grid=this.options.grid.getBoundingClientRect();
  const point={x:s.x-grid.x,y:s.y-grid.y};
  const hit=document.elementFromPoint(s.x,s.y);
  const visible=!!hit&&!hit.closest('.context-bar,.panel-toolbar,header,.block-catalog');
  if(s.lastHit?.point.x===point.x&&s.lastHit.point.y===point.y&&s.lastHit.visible===visible)return;
  s.lastHit={point,visible};
  const previous=this.layout!;
  // Hitting the visible result accepts it even if the original row was somewhere else.
  const placed=s.placeholder;
  if(visible&&s.preview.valid&&previous!==s.preview.origin&&placed&&
    point.x>=placed.x&&point.x<placed.x+placed.width&&point.y>=placed.y&&point.y<placed.y+placed.height){
   this.moveSource(s);
   return;
  }
  const drop=visible?s.geometry.drop(point,s.sourceSize,s.block==='cleanup'):null;
  const accepted=s.preview.propose(drop?.target??null,drop?.size,drop?.miniSlot);
  if(accepted&&s.preview.preview!==previous){
   const resized=previous.rows.find(row=>row.slots.includes(s.block))?.slots.length!==
    s.preview.preview.rows.find(row=>row.slots.includes(s.block))?.slots.length;
   const before=resized?s.node.getBoundingClientRect():null;
   this.options.animate(()=>{this.layout=s.preview.preview;this.options.render();});
   this.moveSource(s);
   if(before)this.morph(s,before);
   this.feedback(s);
  }else{
   this.moveSource(s);
   if(accepted&&this.placeholder.hidden)this.feedback(s);
   else if(!accepted)this.placeholder.hidden=true;
  }
 }
 private feedback(s:Session){
  const source=this.layout!.rows.find(row=>row.slots.includes(s.block))!;
  const cell=this.cells().find(c=>c.row===source.id&&c.slot===source.slots.indexOf(s.block));
  s.placeholder=cell??null;
  this.placeholder.hidden=!cell;
  if(cell)Object.assign(this.placeholder.style,{left:`${cell.x}px`,top:`${cell.y}px`,width:`${cell.width}px`,height:`${cell.height}px`});
 }

 private tick(time:number){
  const s=this.session;if(!s||s.gesture.phase!=='dragging')return;
  const elapsed=Math.min(.05,(time-s.lastTick)/1000);s.lastTick=time;
  const scroller=document.scrollingElement as HTMLElement|null;
  if(scroller)scroller.scrollTop+=scrollSpeed(s.y,innerHeight)*elapsed;
  this.update();s.frame=requestAnimationFrame(next=>this.tick(next));
 }
 private release(s:Session){
  cancelAnimationFrame(s.frame);s.morph?.cancel();s.morph=null;this.session=null;
  if(this.options.grid.hasPointerCapture(s.pointer))this.options.grid.releasePointerCapture(s.pointer);
  s.node.classList.remove('dragging');this.options.grid.classList.remove('drag-active');delete s.node.dataset.dragActive;this.guides.hidden=true;
  this.options.toolbar.inert=this.saving;
 }
 private settle(s:Session,mutation:()=>void){
  this.options.animate(()=>{this.release(s);s.node.style.translate='';s.node.style.transformOrigin='';this.layout=null;mutation();this.options.render();});
 }
 private async finish(s:Session){
  const next=this.layout!;
  // Row UUIDs created during preview are not a user-visible change when the slots return to their origin.
  const changed=JSON.stringify(next.rows.map(r=>r.slots))!==JSON.stringify(s.origin.rows.map(r=>r.slots));
  if(!s.preview.valid||!changed){this.settle(s,()=>{});return;}
  this.saving=true;
  // Keep the optimistic preview visible until commit owns it, then remove the drag presentation.
  this.settle(s,()=>{this.layout=next;});
  try{await this.options.commit(next,s.origin,s.editing);}
  finally{this.layout=null;this.saving=false;this.options.toolbar.inert=false;this.options.render();}
 }
}
