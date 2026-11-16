//
//  gui.mjs
//  Mimic OpenCode
//
//  Created by Василий Маслов on 15.11.2026.
import { Ipc,MenuItem,Panel,Plugin,usePanel } from '@opencode/plugin/gui';
import { Schema } from 'effect';
import { Show,createComponent,createEffect,createMemo,createSignal,onCleanup } from 'solid-js';
import { WebContentsView,shell } from 'electron';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';
import { appPath,supportedDesktop } from './options.mjs';

const sessionSchema=Schema.Struct({
 token:Schema.String,id:Schema.String,directory:Schema.String
});
const panelIPC=Ipc.define({
 id:'mimic.panel',
 methods:{mount:{input:sessionSchema,output:Schema.String},unmount:{input:Schema.String}},
 events:{focus:Schema.String}
});

function mountPanel(ctx,props) {
 const frame=usePanel();
 const ipc=ctx.main(panelIPC);
 const [id,setID]=createSignal();
 const [error,setError]=createSignal('');
 const status=document.createElement('p');
 const sessionKey=createMemo(()=>{
  const session=props.session;
  return !session.server.builtin||session.pending||!session.directory?undefined:JSON.stringify([session.id,session.directory]);
 });
 createEffect(()=>{status.textContent=error();});
 createEffect(()=>{
  const key=sessionKey();
  setID(undefined);
  if(!key)return;
  const [id,directory]=JSON.parse(key);
  const token=crypto.randomUUID();
  let disposed=false;
  setError('Подключение к Mimic…');
  const mounted=ipc.mount({token,id,directory},{signal:AbortSignal.timeout(10000)});
  void mounted.then(value=>{if(!disposed){setID(value);setError('');}}).catch(()=>{
   if(!disposed)setError('Не удалось открыть панель Mimic. Проверьте установленную версию Mimic и перезагрузите плагин.');
  });
  onCleanup(()=>{
   disposed=true;
   void mounted.then(()=>ipc.unmount(token)).catch(()=>{});
  });
 });
 // OpenCode's embed layout keeps bounds and snapshots for one anchor. Give each
 // new WebContentsView its own anchor across session changes.
 return createComponent(Show,{
  keyed:true,
  get when(){return id();},
  get fallback(){return error()?status:undefined;},
  children:embedID=>createComponent(ctx.embeds.View,{
   class:'h-full w-full min-h-0',id:embedID,page:embedID,
   get visible(){return frame.visible();}
  })
 });
}

function setup(ctx) {
 const ipc=ctx.main(panelIPC);
 ipc.on('focus',id=>ctx.tabs.open({server:'sidecar',id},{focus:true}));
 const tab={id:'tasks',title:'Mimic'};
 ctx.add(Panel,{
  id:'tasks',region:'side',width:520,
  list:({open,session})=>session.server.builtin&&open.includes(tab.id)?[tab]:[],
  render:props=>mountPanel(ctx,props)
 });
 ctx.add(MenuItem,()=>{
  const session=ctx.sessions.current();
  if(!session?.server.builtin||session.pending)return;
  return {menu:'session.panel',id:'open',title:'Mimic',
   opened:ctx.layout.state(ctx.id+':tasks',session)!=='closed',
   run:()=>ctx.layout.open(ctx.id+':tasks',session)
  };
 });
}

function main(ctx) {
 const app=appPath(ctx.options);
 const bundle=join(app,'Contents','Resources','Mimic_MimicMCP.bundle');
 const panelPath=join(bundle,'panel.html');
 const panelURL=pathToFileURL(panelPath).href;
 // The MCP SDK uses Node globals at module load. Keep it in Electron's main process.
 const {makeHelper}=createRequire(panelPath)(join(bundle,'open-code-helper.cjs'));
 const helper=makeHelper(app,'--opencode-panel');
 const panels=new Map();
 const panelsByContents=new Map();
 const close=entry=>{
  panels.delete(entry.token);
  panelsByContents.delete(entry.contentsID);
  entry.embed.dispose();
  if(!entry.view.webContents.isDestroyed())entry.view.webContents.close();
 };
 const provider=ctx.provide(panelIPC,{
  mount:async (session,caller)=>{
   if(ctx.cli.version!==supportedDesktop)throw new Error('Mimic requires OpenCode '+supportedDesktop);
   const window=ctx.windows.get(caller.window);
   const local=await ctx.client.session.get({sessionID:session.id});
   if(!window||window.isDestroyed()||local.location.directory!==session.directory||caller.signal.aborted)throw new Error('Invalid local OpenCode session');
   const view=new WebContentsView({
    webPreferences:{preload:join(bundle,'open-code-preload.cjs'),contextIsolation:true,sandbox:true,
     nodeIntegration:false,partition:'mimic-opencode-panel'}
   });
   const contents=view.webContents;
   const browserSession=contents.session;
   browserSession.setPermissionRequestHandler((_contents,permission,answer)=>answer(permission==='clipboard-sanitized-write'));
   browserSession.setPermissionCheckHandler((_contents,permission)=>permission==='clipboard-sanitized-write');
   browserSession.webRequest.onBeforeRequest({urls:['<all_urls>']},(details,answer)=>{
    const url=details.url;
    const panel=panelsByContents.get(details.webContentsId);
    const videoAllowed=details.resourceType==='webSocket'&&panel?.visible&&panel.videoURL===url;
    answer({cancel:!videoAllowed&&url!==panelURL&&!url.startsWith('data:')&&!url.startsWith('blob:')});
   });
   contents.setWindowOpenHandler(()=>({action:'deny'}));
   contents.on('will-navigate',event=>event.preventDefault());
   contents.on('will-attach-webview',event=>event.preventDefault());
   const embed=ctx.embeds.create(view,window);
   const entry={...session,window:caller.window,embed,view,contentsID:contents.id,visible:false,videoURL:null,videoEpoch:0};
   panels.set(session.token,entry);
   panelsByContents.set(contents.id,entry);
   const ownsFrame=event=>event.senderFrame?.parent===null&&event.senderFrame?.url===panelURL;
   embed.on('visible',visible=>{
    entry.visible=visible;
    if(!visible){entry.videoURL=null;entry.videoEpoch++;}
    if(!contents.isDestroyed())contents.send('mimic:visibility',visible);
   });
   contents.ipc.handle('mimic:visibility',event=>ownsFrame(event)&&entry.visible);
   contents.ipc.handle('mimic:tool',async (event,name,args)=>{
    if(!ownsFrame(event)||typeof name!=='string'||!args||typeof args!=='object'||Array.isArray(args))throw new Error('Invalid Mimic panel request');
    const operation=name==='simulator_ui_observe'?args.operation:null;
    if(operation==='simulator_ui_video'||operation==='simulator_ui_video_stop'||operation==='simulator_ui_detach'||
       (operation==='simulator_ui_viewer_heartbeat'&&args.visible===false)){
     entry.videoURL=null;
     entry.videoEpoch++;
    }
    const epoch=entry.videoEpoch;
    const reply=await helper.call(name,args,session);
    if(operation!=='simulator_ui_video'||!entry.visible||entry.videoEpoch!==epoch||panelsByContents.get(contents.id)!==entry)return reply;
    const grant=reply?._meta?.['mimic/simulator'];
    // Admit only this view's current private grant. The file renderer still has
    // no general network access, and the native socket checks the grant token.
    const address=/^ws:\/\/127\.0\.0\.1:([1-9]\d{0,4})$/.exec(grant?.url??'');
    if(grant?.mode==='video'&&address&&Number(address[1])<=65535&&/^[a-f0-9]{64}$/.test(grant.token)){
     entry.videoURL=new URL(grant.url).href;
     grant.openCodeSocket=true;
    }
    return reply;
   });
   contents.ipc.handle('mimic:prompt',async (event,text,newChat)=>{
    if(!ownsFrame(event)||!entry.visible||typeof text!=='string'||typeof newChat!=='boolean'||!text.trim()||Buffer.byteLength(text)>128*1024)return 'unavailable';
    let target;
    try {
     const current=await ctx.client.session.get({sessionID:session.id});
     if(current.location.directory!==session.directory)return 'unavailable';
     target=newChat?await ctx.client.session.create({
      title:'Mimic',location:{directory:session.directory},model:current.model
     }):current;
    }catch{return 'unavailable';}
    try {
     await ctx.client.session.prompt({sessionID:target.id,text,delivery:'queue'});
    }catch{return 'unknown';}
    if(newChat)provider.emit('focus',target.id,caller.window);
    return 'sent';
   });
   contents.ipc.handle('mimic:link',async (event,value)=>{
    if(!ownsFrame(event)||typeof value!=='string'||value.length>4096)return;
    const url=new URL(value);
    if(url.protocol==='https:')await shell.openExternal(url.href);
   });
   try {
    await contents.loadFile(panelPath);
    if(caller.signal.aborted)throw new Error('Mimic panel closed');
    embed.show(true);
    return embed.id;
   }catch(error){
    close(entry);
    throw error;
   }
  },
  unmount:(token,caller)=>{
   const entry=panels.get(token);
   if(entry?.window===caller.window)close(entry);
  }
 });
 ctx.windows.on('close',window=>{for(const entry of panels.values())if(entry.window===window.id)close(entry);});
 ctx.onCleanup(()=>{
  for(const entry of panels.values())close(entry);
  void helper.close();
 });
}
export default Plugin.define({setup,main});
