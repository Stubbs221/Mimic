// Created by Василий Маслов on 06.10.2026.
import tokens from '../Sources/MimicCore/Resources/panel-design-tokens.json';
import type {InsertionTarget, Row} from './layout';

export type Point={x:number;y:number};
export type Cell=Point&{row:string;slot:number;width:number;height:number};
type BlockSize='full'|'mini';
export type Drop={target:InsertionTarget;size:BlockSize;miniSlot?:number};

/** Pointer movement owns activation; a stationary press keeps its normal click. */
export class DragGesture {
 phase:'idle'|'waiting'|'dragging'='idle';
 private origin:Point={x:0,y:0};

 press(point:Point){
  if(this.phase!=='idle')return;
  this.origin=point;
  this.phase='waiting';
 }

 /** Returns true only for the movement that lifts the card. */
 move(point:Point){
  if(this.phase!=='waiting'||Math.hypot(point.x-this.origin.x,point.y-this.origin.y)<4)return false;
  this.phase='dragging';
  return true;
 }
}

export function scrollSpeed(y:number,height:number){
 if(y<48)return -400*Math.min(1,Math.max(0,(48-y)/48));
 if(y>height-48)return 400*Math.min(1,Math.max(0,(y-height+48)/48));
 return 0;
}

/** Stable, collapsed measurements shared by pointer movement, autoscroll and pointer-up. */
export class DropGeometry {
 private readonly rows:{id:string;mini:boolean;top:number;bottom:number;cells:Cell[]}[];

 constructor(rows:Row[],cells:Cell[],private readonly width:number){
  this.rows=rows.flatMap(row=>{
   const slots=cells.filter(cell=>cell.row===row.id);
   if(slots.length===0)return [];
   return [{
    id:row.id,mini:row.slots.length===2,cells:slots,
    top:Math.min(...slots.map(cell=>cell.y)),bottom:Math.max(...slots.map(cell=>cell.y+cell.height))
   }];
  });
 }

 /** Mini slots accept an exact half. Row gaps take the size from the horizontal position. */
 drop(point:Point,sourceSize:BlockSize,miniOnly:boolean):Drop|null{
  const last=this.rows.at(-1);
  if(!last||this.width<=0||point.x<0||point.x>this.width||point.y<0||point.y>last.bottom+32)return null;
  const edge=8,half=point.x<this.width/2?0:1;
  const index=this.rows.findIndex(row=>point.y<row.bottom-edge);
  const row=this.rows[index];
  if(row&&point.y>row.top+edge){
   if(row.mini){
    const distance=(cell:Cell)=>Math.hypot(
     Math.max(cell.x-point.x,0,point.x-cell.x-cell.width),
     Math.max(cell.y-point.y,0,point.y-cell.y-cell.height)
    );
    const cell=row.cells.reduce((nearest,next)=>distance(next)<distance(nearest)?next:nearest);
    return {target:{row:row.id,slot:cell.slot},size:'mini'};
   }
   const before=point.y<(row.top+row.bottom)/2?row.id:this.rows[index+1]?.id;
   return {target:{before},size:sourceSize,miniSlot:sourceSize==='mini'?half:undefined};
  }
  const sideInset=this.width*tokens.metrics.dragMiniZonePercent/100;
  const size=miniOnly||point.x<=sideInset||point.x>=this.width-sideInset?'mini':'full';
  return {target:{before:row?.id},size,miniSlot:size==='mini'?half:undefined};
 }
}
