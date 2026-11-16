//
//  vision.mjs
//  Mimic OpenCode
//
//  Created by Василий Маслов on 15.11.2026.
import { mkdtemp,rm,writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { isAbsolute,join } from 'node:path';
import { makeMCPClient } from './helper.mjs';
import { codingPlanCredential } from './usage.mjs';

/** Use the installed Z.ai Vision MCP only for an explicitly requested visual analysis. */
export function registerVision(editor,ctx,helper,observation) {
 const command=ctx.options?.visionCommand;
 if(typeof command!=='string'||!isAbsolute(command)||!observation)return;
 editor.add({
  name:'mimic_analyze_simulator_frame',
  description:'Analyze a selected simulator frame with Z.ai Vision MCP. Use only when the user explicitly asks for visual analysis and authorizes sending the frame to Z.ai. Request a fresh observation when needed.',
  input:{...observation.inputSchema,properties:{...observation.inputSchema.properties,
   prompt:{type:'string',minLength:1,maxLength:4000}},
   required:[...(observation.inputSchema.required??[]),'prompt']},
  execute:async ({prompt,...input},context)=>{
   const credential=await codingPlanCredential(ctx);
   if(!credential)return {content:'Connect Z.AI Coding Plan in OpenCode to use Vision.'};
   const session=await ctx.session.get({sessionID:context.sessionID});
   const capture=await helper.call(observation.name,input,{id:session.id,directory:session.location.directory},context.signal);
   const image=capture.content.find(part=>part.type==='image'&&part.mimeType==='image/jpeg');
   if(capture.isError||!image)return {content:'Mimic could not provide a simulator frame.'};
   const temp=await mkdtemp(join(tmpdir(),'mimic-vision-'));
   const vision=makeMCPClient(command,[],{Z_AI_API_KEY:credential.key,Z_AI_MODE:'ZAI'});
   try {
    const file=join(temp,'frame.jpg');
    await writeFile(file,Buffer.from(image.data,'base64'),{mode:0o600});
    const reply=await vision.request('image_analysis',{image_source:file,prompt},context.signal,undefined,90000);
    if(reply.isError)return {content:'Z.ai Vision could not analyze the simulator frame.'};
    return {content:reply.content.filter(part=>part.type==='text').map(part=>part.text).join('\n').slice(0,16000)};
   }catch{
    return {content:'Z.ai Vision is unavailable.'};
   }finally{
    await vision.close();
    await rm(temp,{recursive:true,force:true});
   }
  }
 });
}
