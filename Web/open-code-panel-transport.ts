//
//  open-code-panel-transport.ts
//  Mimic Web
//
//  Created by Василий Маслов on 15.11.2026.
import type {CallToolResult} from '@modelcontextprotocol/sdk/types.js';
import {panelToolResult} from './mcp-panel-transport';
import {ToolFailure,type PanelTransport} from './panel-transport';

export interface OpenCodePanelHost {
 call(name:string,args:Record<string,unknown>):Promise<CallToolResult>;
 sendMessage(text:string,newChat:boolean):Promise<'sent'|'unavailable'|'unknown'>;
 openLink(url:string):Promise<void>;
 onVisibility(callback:(visible:boolean)=>void):void;
}

export class OpenCodePanelTransport implements PanelTransport {
 constructor(private host:OpenCodePanelHost,private fallback:string,private unknown:string){}

 async call<T=any>(name:string,args:Record<string,unknown>={}):Promise<T>{
  const result=await this.host.call(name,args).catch(()=>{throw new ToolFailure(this.fallback,'unavailable');});
  return panelToolResult(result,name,this.fallback);
 }

 async sendMessage(text:string,newChat=false){
  const outcome=await this.host.sendMessage(text,newChat).catch(()=>'unknown');
  if(outcome!=='sent')throw new ToolFailure(outcome==='unknown'?this.unknown:this.fallback,outcome);
 }

 async openLink(url:string){await this.host.openLink(url);}
}
