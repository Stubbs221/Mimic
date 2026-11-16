// Created by Василий Маслов on 08.10.2026.
export type CodexAppearance='tileGrid'|'windows95'|'windowsXP';
export type AppearanceSnapshot={version:1;selection:CodexAppearance;revision:number;persistenceFailed?:boolean};
export const appearances:CodexAppearance[]=['tileGrid','windows95','windowsXP'];
export function isRetro(value:CodexAppearance|undefined){return value==='windows95'||value==='windowsXP';}

/** The removed appearance is accepted only as persisted input, never exposed as a selectable mode. */
export function resolveAppearance(value:unknown,previous:CodexAppearance='tileGrid'):CodexAppearance{
 return value==='legacy'?'tileGrid':appearances.includes(value as CodexAppearance)?value as CodexAppearance:previous;
}

/** A stale poll cannot roll back an acknowledged choice; normalization preserves its revision. */
export class AppearanceState {
 snapshot:AppearanceSnapshot|null=null;
 selection:CodexAppearance='tileGrid';
 accept(value:unknown,previousAppearance:unknown){
  if(value&&typeof value==='object'){
   const input=value as AppearanceSnapshot;
   const validSelection=(input as {selection:unknown}).selection==='legacy'||appearances.includes(input.selection);
   const next={...input,selection:resolveAppearance(input.selection)};
   if(input.version===1&&validSelection&&Number.isSafeInteger(next.revision)&&next.revision>=0&&(!this.snapshot||next.revision>this.snapshot.revision||next.revision===this.snapshot.revision&&next.selection===this.snapshot.selection)){
    this.snapshot=next;this.selection=next.selection;
   }
  }
  if(!this.snapshot)this.selection=resolveAppearance(previousAppearance,this.selection);
  return this.selection;
 }
}
