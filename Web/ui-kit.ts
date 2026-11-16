// Created by Василий Маслов on 29.10.2026.
import tokens from '../Sources/MimicCore/Resources/panel-design-tokens.json';
import {isRetro,type CodexAppearance} from './appearance';
export {setTooltip} from './tooltip';

export type ColorRole=keyof typeof tokens.palettes.light;
export type MetricRole=keyof typeof tokens.metrics;
export type TextRole=keyof typeof tokens.typography;
export type ControlTone='primary'|'secondary'|'quiet'|'destructive';
export const designTokens=tokens;

/** Runtime skin changes never replace controls, their focus, drafts or event handlers. */
export function color(role:ColorRole,appearance:CodexAppearance,dark=false):string{
 return isRetro(appearance)?tokens.retroPalettes[appearance as 'windows95'|'windowsXP'][role]:tokens.palettes[dark?'dark':'light'][role];
}
export function metric(role:MetricRole){return tokens.metrics[role];}

/** Shared DOM construction keeps native HTML semantics and the caller's retained ownership. */
export function element<K extends keyof HTMLElementTagNameMap>(tag:K,text='',className=''):HTMLElementTagNameMap[K]{
 const node=document.createElement(tag);node.textContent=text;node.className=className;
 if(['button','input','select','textarea','progress'].includes(tag))node.dataset.ui=tag;
 return node;
}
/** Compatibility adapter for existing callers whose second parameter is the class name. */
export function classifiedElement<K extends keyof HTMLElementTagNameMap>(tag:K,className='',text=''){return element(tag,text,className);}
export function button(label:string,action:()=>void,disabled=false,className=''){
 const node=element('button',label,className);node.type='button';node.disabled=disabled;node.onclick=action;return node;
}
export function field(label:string,value='',options:{secret?:boolean;disabled?:boolean;error?:string}={}){
 const host=element('label','','ui-field'),caption=element('span',label),input=element('input');
 input.type=options.secret?'password':'text';input.value=value;input.disabled=!!options.disabled;host.append(caption,input);
 if(options.error){input.setAttribute('aria-invalid','true');const error=element('span',options.error,'ui-field-error');error.id='field-error-'+crypto.randomUUID();input.setAttribute('aria-describedby',error.id);host.append(error);}
 return {host,input};
}
export function surface(title:string){const host=element('section','','card ui-surface');host.append(element('h2',title));return host;}
export function status(label:string,state:string){const node=element('span',label,'status '+state);node.dataset.ui='status';node.dataset.status=state;return node;}
/** A null fraction removes the value attribute: unknown work never acquires a fabricated percentage. */
export function progress(node:HTMLProgressElement,fraction:number|null,label:string){
 node.max=1;node.setAttribute('aria-label',label);
 if(fraction===null||!Number.isFinite(fraction)){node.removeAttribute('value');node.removeAttribute('aria-valuenow');}
 else{node.value=Math.max(0,Math.min(1,fraction));node.setAttribute('aria-valuenow',String(Math.round(node.value*100)));}
}
