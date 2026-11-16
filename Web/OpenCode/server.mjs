//
//  server.mjs
//  Mimic OpenCode
//
//  Created by Василий Маслов on 15.11.2026.
import { makeHelper } from './helper.mjs';
import { appPath } from './options.mjs';
import {readUsage,usageRPC} from './usage.mjs';
import {registerVision} from './vision.mjs';

/** OpenCode's tool context supplies the active chat identity without extending public Mimic schemas. */
export default {
 id:'mimic',
 async setup(ctx) {
  const helper=makeHelper(appPath(ctx.options),'--opencode-agent');
  let stage='helper';
  try {
   const catalogue=await helper.tools();
   stage='tool catalogue';
   await ctx.tool.transform(editor=>{
    for(const tool of catalogue) {
     if(tool.name==='open_panel'||!tool._meta?.ui?.visibility?.includes('model'))continue;
     editor.add({
      name:'mimic_'+tool.name,
      description:tool.description+(tool.annotations?.readOnlyHint===false?' Execute only the action explicitly requested by the user. Never replay a mutation with unknown status.':''),
      input:tool.inputSchema,
      execute:async (input,context)=>{
       const session=await ctx.session.get({sessionID:context.sessionID});
       const directory=session.location.directory;
       const result=await helper.call(tool.name,input,{id:context.sessionID,directory},context.signal);
       const content=result.content.flatMap(part=>{
        if(part.type==='text')return [{type:'text',text:part.text}];
        if(part.type==='image'&&['image/png','image/jpeg'].includes(part.mimeType))
         return [{type:'file',uri:'data:'+part.mimeType+';base64,'+part.data,mime:part.mimeType}];
        return [];
       });
       if(result.structuredContent)content.push({type:'text',text:JSON.stringify(result.structuredContent)});
       return {content};
      }
     });
    }
    registerVision(editor,ctx,helper,catalogue.find(tool=>tool.name==='observe_simulator'));
   });
   stage='usage';
   await ctx.rpc.register(usageRPC,{usage:(_input,context)=>readUsage(ctx,context.signal).catch(()=>({windows:[]}))});
   return ()=>helper.close();
  }catch(error){
   await helper.close();
   throw new Error('Mimic plugin setup failed ('+stage+').',{cause:error});
  }
 }
};
