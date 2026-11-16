//
//  preload.cjs
//  Mimic OpenCode
//
//  Created by Василий Маслов on 15.11.2026.
const { contextBridge,ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('mimicOpenCode', {
 call:(name,args)=>ipcRenderer.invoke('mimic:tool',name,args),
 sendMessage:(text,newChat)=>ipcRenderer.invoke('mimic:prompt',text,newChat),
 openLink:url=>ipcRenderer.invoke('mimic:link',url),
 onVisibility:callback=>{
  let signalled=false;
  ipcRenderer.on('mimic:visibility',(_event,visible)=>{signalled=true;callback(visible);});
  void ipcRenderer.invoke('mimic:visibility').then(visible=>{if(!signalled)callback(visible);}).catch(()=>{});
 }
});
