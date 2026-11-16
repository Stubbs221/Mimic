//
//  helper.mjs
//  Mimic OpenCode
//
//  Created by Василий Маслов on 15.11.2026.
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';
import { CallToolResultSchema } from '@modelcontextprotocol/sdk/types.js';
import { join } from 'node:path';

/** One helper transport with bounded calls. Reconnecting never repeats the failed request. */
export function makeHelper(app,mode) {
 return makeMCPClient(join(app,'Contents','Helpers','MimicMCP'),[mode],undefined,'mimic-'+mode.slice(2));
}

export function makeMCPClient(command,args,env,expectedServer) {
 let current;
 function connect() {
  if(current)return current.pending;
  const client=new Client({name:'Mimic OpenCode',version:'1.0.0'});
  const transport=new StdioClientTransport({command,args,env,stderr:'ignore'});
  const entry={client,pending:undefined};
  current=entry;
  client.onclose=()=>{if(current===entry)current=undefined;};
  entry.pending=client.connect(transport,{timeout:5000}).then(()=>{
   if(expectedServer&&client.getServerVersion()?.name!==expectedServer)throw new Error('Incompatible Mimic helper');
   return client;
  }).catch(async error=>{
   if(current===entry)current=undefined;
   await transport.close();
   throw error;
  });
  return entry.pending;
 }
 return {
  async tools(){return (await (await connect()).listTools()).tools;},
  async call(name,args,session,signal) {
   return this.request(name,args,signal,{
    'mimic/openCodeSession':session.id,'mimic/openCodeDirectory':session.directory
   });
  },
  async request(name,args,signal,metadata,timeout=name==='get_build_configuration'?135000:32000) {
   const client=await connect();
   return client.request({method:'tools/call',params:{name,arguments:args,_meta:metadata}},
    CallToolResultSchema,{timeout,signal});
  },
  close() {
   const entry=current;
   current=undefined;
   return entry?.client.close();
  }
 };
}
