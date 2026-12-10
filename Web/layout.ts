// Created by Василий Маслов on 06.10.2026.
/** Serialized counterpart of MimicCore.PanelLayout. Mutations return validated transaction values. */
export const catalog=['bootstrap','utils','builds','ci','simulators','ai','workItem','generateUI','generateModule','generateFeature','localization','protocols','format','cleanup','uiTests','qualityGates','beta','macros'] as const;
export type Block=typeof catalog[number]|`profile:${string}:${string}`;
export type Row={id:string;slots:(Block|null)[]};
export type Layout={version:number;revision:number;rows:Row[]};
export type InsertionTarget={row:string;slot:number}|{before?:string};
export const standard=():Layout=>({version:1,revision:0,rows:[['bootstrap'],['utils','builds'],['ci','simulators']].map(slots=>({id:crypto.randomUUID(),slots:slots as Block[]}))});
export function validate(layout:Layout){const blocks=layout.rows.flatMap(row=>row.slots.filter(Boolean));if(layout.version!==1||!Number.isSafeInteger(layout.revision)||layout.revision<0||layout.rows.length>catalog.length+32||new Set(layout.rows.map(r=>r.id)).size!==layout.rows.length||layout.rows.some(r=>![1,2].includes(r.slots.length)||!r.slots.some(Boolean)||r.slots.length===1&&r.slots.includes('cleanup'))||new Set(blocks).size!==blocks.length||blocks.some(b=>!catalog.some(item=>item===b)&&!/^profile:[a-zA-Z0-9._-]{1,100}:[a-zA-Z0-9._-]{1,100}$/.test(String(b))))throw new Error('layout.invalid');return layout;}
export function change(layout:Layout,operation:(value:Layout)=>void){const next=structuredClone(layout);operation(next);return validate(next);}
export function remove(layout:Layout,block:Block){for(const row of layout.rows)row.slots=row.slots.map(b=>b===block?null:b);layout.rows=layout.rows.filter(r=>r.slots.some(Boolean));}
export function add(layout:Layout,block:Block,size:'full'|'mini'='full',before?:string){if(layout.rows.some(r=>r.slots.includes(block)))throw new Error('layout.duplicate');const index=before?layout.rows.findIndex(r=>r.id===before):layout.rows.length;if(index<0)throw new Error('layout.invalid');layout.rows.splice(index,0,{id:crypto.randomUUID(),slots:size==='full'&&block!=='cleanup'?[block]:[block,null]});}
export function move(layout:Layout,block:Block,before?:string,slot?:number){const row=layout.rows.find(r=>r.slots.includes(block));if(!row)throw new Error('layout.invalid');if(slot!==undefined){const target=layout.rows.find(r=>r.id===before);if(!target||target.slots.length!==2||![0,1].includes(slot)||target.slots[slot]!==null||row.slots.length!==2)throw new Error('layout.occupied');remove(layout,block);target.slots[slot]=block;}else{if(row.id===before)return;const size=row.slots.length===1?'full':'mini';remove(layout,block);add(layout,block,size,before);}}
export function resize(layout:Layout,block:Block,size:'full'|'mini'){const row=layout.rows.find(r=>r.slots.includes(block));if(!row||block==='cleanup'&&size==='full')throw new Error('layout.invalid');if(row.slots.length===(size==='full'?1:2))return;if(size==='mini')row.slots=[block,null];else{const other=row.slots.find(b=>b&&b!==block);row.slots=[block];if(other)layout.rows.splice(layout.rows.indexOf(row)+1,0,{id:crypto.randomUUID(),slots:[other,null]});}}
export function replace(layout:Layout,block:Block,next:Block){if(layout.rows.some(r=>r.slots.includes(next)))throw new Error('layout.duplicate');const row=layout.rows.find(r=>r.slots.includes(block));if(!row)throw new Error('layout.invalid');row.slots[row.slots.indexOf(block)]=next;if(next==='cleanup'&&row.slots.length===1)row.slots.push(null);}

/** Mirrors PanelLayout.insert: rotate within a mini run; displace to a vacancy across full rows. */
export function insert(layout:Layout,block:Block,destination:InsertionTarget,size?:'full'|'mini',miniSlot?:number,generatedRowIDs:string[]=[]){
 const source=layout.rows.findIndex(row=>row.slots.includes(block));
 if(source<0)throw new Error('layout.invalid');
 const sourceRow=layout.rows[source];
 const sourceSlot=sourceRow.slots.indexOf(block);
 const destinationSize=size??(sourceRow.slots.length===1?'full':'mini');
 if(block==='cleanup'&&destinationSize==='full'||miniSlot!==undefined&&![0,1].includes(miniSlot))throw new Error('layout.invalid');
 const next=structuredClone(layout);
 if(!('slot'in destination)){
  const index=destination.before?layout.rows.findIndex(row=>row.id===destination.before):layout.rows.length;
  if(index<0)throw new Error('layout.invalid');
  if(size===undefined&&miniSlot===undefined&&index===source)return;
  const reusesRow=sourceRow.slots.filter(Boolean).length===1;
  const id=reusesRow?sourceRow.id:generatedRowIDs[0]??crypto.randomUUID();
  const slots=destinationSize==='full'?[block]:miniSlot===1?[null,block]:[block,null];
  remove(next,block);
  next.rows.splice(reusesRow&&source<index?index-1:index,0,{id,slots});
 }else{
  const target=layout.rows.findIndex(row=>row.id===destination.row),slot=destination.slot;
  if(target<0||destinationSize!=='mini'||layout.rows[target].slots.length!==2||![0,1].includes(slot))throw new Error('layout.invalid');
  if(source===target&&sourceSlot===slot)return;
  if(layout.rows[target].slots[slot]===null){next.rows[source].slots[sourceSlot]=null;next.rows[target].slots[slot]=block;}
  else{
   let start=target,end=target;while(start>0&&layout.rows[start-1].slots.length===2)start--;while(end+1<layout.rows.length&&layout.rows[end+1].slots.length===2)end++;
   if(source>=start&&source<=end){const slots=layout.rows.slice(start,end+1).flatMap(r=>r.slots);slots.splice((source-start)*2+sourceSlot,1);slots.splice((target-start)*2+slot,0,block);for(let index=start;index<=end;index++)next.rows[index].slots=slots.slice((index-start)*2,(index-start)*2+2);}
   else{next.rows[source].slots[sourceSlot]=null;let carry:Block|null=block;for(let index=target;index<=end&&carry!==null;index++)for(let half=index===target?slot:0;half<2&&carry!==null;half++){const displaced=next.rows[index].slots[half];next.rows[index].slots[half]=carry;carry=displaced;}if(carry!==null)next.rows.splice(end+1,0,{id:generatedRowIDs[0]??crypto.randomUUID(),slots:[carry,null]});}
  }
  next.rows=next.rows.filter(r=>r.slots.some(Boolean));
 }
 validate(next);layout.rows=next.rows;
}


/** Fills earlier vacancies across full rows while retaining a deliberate drop's exact half. */
export function compact(layout:Layout,pinned?:Block){
 const positions=layout.rows.flatMap((row,index)=>row.slots.length===2?[{row:index,slot:0},{row:index,slot:1}]:[]);
 for(let index=0;index<positions.length;index++){
  const position=positions[index];if(layout.rows[position.row].slots[position.slot]!==null)continue;
  const next=positions.slice(index+1).find(p=>{const value=layout.rows[p.row].slots[p.slot];return value!==null&&value!==pinned;});
  if(next){layout.rows[position.row].slots[position.slot]=layout.rows[next.row].slots[next.slot];layout.rows[next.row].slots[next.slot]=null;}
 }
 layout.rows=layout.rows.filter(r=>r.slots.some(Boolean));return layout;
}

/** Mirrors PanelDragTransaction: proposals use original row identities throughout preview reflow. */
export class DragPreview {
 readonly origin:Layout;preview:Layout;target:InsertionTarget|null=null;valid=false;
 private size?:'full'|'mini';private side?:number;private readonly rowIDs=[crypto.randomUUID()];
 constructor(origin:Layout,readonly block:Block){this.origin=structuredClone(origin);this.preview=structuredClone(origin);}
 propose(destination:InsertionTarget|null,size?:'full'|'mini',miniSlot?:number){
  if(!destination){this.valid=false;return false;}
  if(this.block==='cleanup')size='mini';
  try{
   if(JSON.stringify(destination)===JSON.stringify(this.target)&&this.size===size&&this.side===miniSlot){this.valid=true;return true;}
   let next=change(this.origin,layout=>insert(layout,this.block,destination,size,miniSlot,this.rowIDs));
   if(JSON.stringify(next.rows.map(r=>r.slots))===JSON.stringify(this.origin.rows.map(r=>r.slots)))next=this.origin;
   this.preview=next;this.target=destination;this.size=size;this.side=miniSlot;this.valid=true;return true;
  }catch{this.valid=false;return false;}
 }
}
