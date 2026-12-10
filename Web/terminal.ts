import {color} from './ui-kit';
import type {CodexAppearance} from './appearance';
// Created by Василий Маслов on 06.10.2026.
import { Terminal } from '@xterm/xterm';
import { FitAddon } from '@xterm/addon-fit';
import {BootstrapTerminalPlaceholder,type BootstrapPlaceholderLabels} from './bootstrap-terminal-placeholder';
import {panelIsHidden} from './panel-visibility';
type Tool=(name:string,args?:Record<string,unknown>)=>Promise<any>;
const bytes=(value:string)=>Uint8Array.from(atob(value),c=>c.charCodeAt(0));
const base64=(value:Uint8Array)=>btoa(Array.from(value,b=>String.fromCharCode(b)).join(''));
const utf8=new TextEncoder();
/** Click selection leaves inactive wheel gestures to the document and clears on outside presses. */
export class TerminalSelection {
 private active=false;
 get selected(){return this.active;}
 private press=(event:PointerEvent)=>{if(!this.host.hidden&&!this.host.inert)this.select(this.host.contains(event.target as Node));};
 private blur=()=>this.select(false);
 private focus=()=>{if(!this.active)(document.activeElement as HTMLElement)?.blur();};
 private wheel=(event:WheelEvent)=>{if(!this.active)event.stopImmediatePropagation();};
 constructor(private host:HTMLElement,private changed:(selected:boolean)=>void=()=>{}){
  this.host.classList.add('terminal-selectable');this.host.dataset.selected='false';
  window.addEventListener('blur',this.blur);document.addEventListener('pointerdown',this.press,true);this.host.addEventListener('focusin',this.focus);
  this.host.addEventListener('wheel',this.wheel,{capture:true,passive:true});
 }
 select(selected:boolean){if(selected===this.active)return;this.active=selected;this.host.dataset.selected=String(selected);this.changed(selected);if(!selected&&this.host.contains(document.activeElement))(document.activeElement as HTMLElement)?.blur();}
 dispose(){this.select(false);window.removeEventListener('blur',this.blur);document.removeEventListener('pointerdown',this.press,true);this.host.removeEventListener('focusin',this.focus);this.host.removeEventListener('wheel',this.wheel,true);}
}

/** One xterm instance survives polls, collapse and layout edits. No plaintext is sent to model context. */
export class PrivateTerminal {
 readonly host=document.createElement('div');
 private terminal=new Terminal({convertEol:false,fontSize:12,scrollback:1500,allowProposedApi:false});
 private fit=new FitAddon();
 private channel:{channelID:string;taskID:string;threadID:string;expiresAt?:string}|null=null;
 private key:CryptoKey|null=null;
 private sent=0;private received=0;private polling=false;private canInput=false;private inputQueue=Promise.resolve();private timer?:ReturnType<typeof setInterval>;
 private subscription:ReturnType<Terminal['onData']>;
 private generation=0;private observer:ResizeObserver;
 private taskID:string|null=null;private finished=false;private status='running';private visible=true;
 private message=document.createElement('p');
 private presentation='';
 private selection:TerminalSelection|null=null;
 private placeholder:BootstrapTerminalPlaceholder|null=null;private platform:'ios'|'tvos'='ios';private hasOutput=false;
 private outputUnavailable=false;
 private visibilityChanged=()=>{
  this.updateInput();this.syncPolling(true);
  if(this.visible&&!panelIsHidden())this.refit();
 };
 setBootstrapPlaceholder(labels:BootstrapPlaceholderLabels,platform:'ios'|'tvos',showsExampleWhenUnavailable=false){
  if(!this.selection)this.selection=new TerminalSelection(this.host,selected=>{this.updateInput();if(selected)this.terminal.focus();});
  if(!this.placeholder){this.placeholder=new BootstrapTerminalPlaceholder(labels,showsExampleWhenUnavailable);this.host.append(this.placeholder.host);}
  this.platform=platform;this.updatePlaceholder();
 }
 private updatePlaceholder(){
  if(!this.placeholder)return;
  const state=this.hasOutput?null:this.finished?'unavailable':this.status==='queued'?'queued':this.status==='running'?'running':'unavailable';
  this.placeholder.update(state,this.platform);this.message.hidden=true;this.host.dataset.placeholder=String(state!==null);
  this.host.dataset.outputUnavailable=String(state==='unavailable'&&this.outputUnavailable);
  this.host.querySelector('.xterm')?.setAttribute('aria-hidden',String(state!==null));
 }
 constructor(private tool:Tool,private onError:(error:unknown)=>void,private labels={waiting:'Waiting for output…',unavailable:'Output unavailable'}){
  this.host.className='terminal-host';this.terminal.options.disableStdin=true;this.terminal.loadAddon(this.fit);this.terminal.open(this.host);this.message.className='terminal-message';this.host.append(this.message);
  this.subscription=this.terminal.onData(input=>this.enqueue({input}));
  this.observer=new ResizeObserver(()=>this.refit());this.observer.observe(this.host);
  document.addEventListener('visibilitychange',this.visibilityChanged);
 }
 private aad(direction:string,sequence:number){const c=this.channel!;return utf8.encode(`${c.channelID}|${c.taskID}|${c.threadID}|${direction}|${sequence}`);}
 private enqueue(payload:Record<string,unknown>){const channel=this.channel;if(!channel||!this.canInput||!this.visible||this.status!=='running'||('input' in payload&&this.selection&&!this.selection.selected))return;this.inputQueue=this.inputQueue.then(()=>this.channel===channel?this.send(payload):undefined).catch(this.onError);}
 /** Repaint the existing screen without replacing its buffer or channel. */
 setBootstrapPresentation(fontSize:number,dark:boolean,increasedContrast=false,appearance:CodexAppearance='tileGrid'){
  const palette={terminal:color('terminal',appearance,dark),terminalText:color('terminalText',appearance,dark)};
  const signature=`${fontSize}-${dark}-${increasedContrast}-${appearance}-${palette.terminal}`;if(signature===this.presentation)return;this.presentation=signature;
  const buffer=this.terminal.buffer.active,row=buffer.viewportY,following=row===buffer.baseY;
  // ANSI slots encode terminal output, independent of the host light/dark scheme.
  const ansi=['#202833','#F08D91','#9EC89B','#E3C182','#91B5E0','#C9A4DA','#8ECACE','#DCE3ED','#A6B3C5','#FFADB0','#B8DCAF','#F3D6A0','#B1CEF2','#DABCE8','#B1E1E3','#FFFFFF'];
  const keys=['black','red','green','yellow','blue','magenta','cyan','white','brightBlack','brightRed','brightGreen','brightYellow','brightBlue','brightMagenta','brightCyan','brightWhite'];
  this.terminal.options.fontSize=fontSize;this.terminal.options.theme={background:palette.terminal,foreground:palette.terminalText,cursor:palette.terminalText,selectionBackground:'#3D4C63',...Object.fromEntries(keys.map((key,i)=>[key,ansi[i]]))};
  this.host.dataset.fontSize=String(fontSize);
  this.refit(row,following);
 }
 private refit(row=this.terminal.buffer.active.viewportY,following=row===this.terminal.buffer.active.baseY){
  if(this.visible&&this.host.getBoundingClientRect().width>20){this.fit.fit();if(following)this.terminal.scrollToBottom();else this.terminal.scrollToLine(Math.min(row,this.terminal.buffer.active.baseY));this.enqueue({columns:this.terminal.cols,rows:this.terminal.rows});}
 }
 setVisibility(visible:boolean){const changed=this.visible!==visible;this.visible=visible;if(!visible)this.selection?.select(false);this.host.inert=!visible;this.updateInput();if(changed)this.syncPolling(true);if(visible&&!panelIsHidden())this.refit();if(!visible&&this.host.contains(document.activeElement))(document.activeElement as HTMLElement)?.blur();}
 setTaskStatus(status:string){this.status=status;this.updateInput();this.updatePlaceholder();}
 private updateInput(){this.terminal.options.disableStdin=!this.visible||panelIsHidden()||!this.canInput||this.status!=='running'||!!this.selection&&!this.selection.selected;}
 private canPoll(){return this.visible&&!panelIsHidden()&&!!this.channel&&!this.finished;}
 private syncPolling(resume=false){
  if(!this.canPoll()){clearInterval(this.timer);this.timer=undefined;return;}
  this.timer??=setInterval(()=>void this.poll(),700);
  if(resume)void this.poll();
 }
 async attach(taskID:string){if(this.taskID===taskID)return;await this.open(taskID);}
 private async open(taskID:string){const closing=this.detach(),generation=this.generation;this.taskID=taskID;this.finished=false;this.message.hidden=false;this.message.textContent='';this.updatePlaceholder();await closing;
  if(generation!==this.generation)return;
  const pair=await crypto.subtle.generateKey({name:'ECDH',namedCurve:'P-256'},false,['deriveBits']);
  const publicKey=new Uint8Array(await crypto.subtle.exportKey('raw',pair.publicKey));
  const channel=await this.tool('panel_terminal_open',{taskID,publicKey:base64(publicKey)});
  const peer=await crypto.subtle.importKey('raw',bytes(channel.publicKey),{name:'ECDH',namedCurve:'P-256'},false,[]);
  const shared=await crypto.subtle.deriveBits({name:'ECDH',public:peer},pair.privateKey,256);
  const material=await crypto.subtle.importKey('raw',shared,'HKDF',false,['deriveKey']);
  const key=await crypto.subtle.deriveKey({name:'HKDF',hash:'SHA-256',salt:utf8.encode(channel.channelID),info:utf8.encode('mimic-panel-terminal-v1')},material,{name:'AES-GCM',length:256},false,['encrypt','decrypt']);
  if(generation!==this.generation){await this.tool('panel_terminal_close',{channelID:channel.channelID}).catch(()=>{});return;}this.key=key;
  this.channel=channel;this.sent=0;this.received=0;this.terminal.reset();if(this.visible&&!panelIsHidden())this.fit.fit();this.syncPolling();await this.poll();
 }
 private async send(payload:Record<string,unknown>){if(!this.channel||!this.key)return;const channel=this.channel,sequence=this.sent+1,iv=crypto.getRandomValues(new Uint8Array(12));
  const encrypted=new Uint8Array(await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:this.aad('input',sequence)},this.key,utf8.encode(JSON.stringify(payload))));
  const combined=new Uint8Array(iv.length+encrypted.length);combined.set(iv);combined.set(encrypted,iv.length);
  if(this.channel!==channel)return;
  this.sent=sequence;
  try{await this.tool('panel_terminal_send',{channelID:channel.channelID,packet:{sequence,data:base64(combined)}});}catch(e){if(this.channel===channel){this.channel=null;this.key=null;this.canInput=false;this.updateInput();throw e;}}
 }
 private async poll(){if(this.polling||!this.canPoll()||!this.channel||!this.key)return;const channel=this.channel;
  // A long suspension can outlive the encrypted channel. Reopen for the same task's replay.
  if(channel.expiresAt&&Date.parse(channel.expiresAt)<=Date.now()){try{await this.open(channel.taskID);}catch(error){this.onError(error);}return;}
  this.polling=true;try{
  const packet=await this.tool('panel_terminal_poll',{channelID:channel.channelID});if(this.channel!==channel)return;
  if(packet.sequence!==this.received+1)throw new Error('terminal.sequence');const combined=bytes(packet.data);
  const plaintext=await crypto.subtle.decrypt({name:'AES-GCM',iv:combined.slice(0,12),additionalData:this.aad('output',packet.sequence)},this.key,combined.slice(12));
  if(this.channel!==channel)return;
  this.received=packet.sequence;const output=JSON.parse(new TextDecoder().decode(plaintext));if(output.reset)this.terminal.reset();if(output.bytes)this.terminal.write(bytes(output.bytes));
  this.canInput=output.canInput;this.finished=output.finished===true;this.updateInput();
  this.message.hidden=output.outputAvailable!==false||!!output.bytes;
  this.message.textContent=this.finished?this.labels.unavailable:this.labels.waiting;
  this.hasOutput=this.hasOutput||!!output.bytes||output.outputAvailable===true;
  this.outputUnavailable=output.outputAvailable===false;
  this.updatePlaceholder();
 }catch(e){if(this.channel===channel){this.channel=null;this.key=null;this.canInput=false;this.updateInput();this.onError(e);}}finally{this.polling=false;this.syncPolling();}}
 async detach(){this.selection?.select(false);this.generation++;this.taskID=null;this.finished=false;this.hasOutput=false;this.outputUnavailable=false;this.updatePlaceholder();const channel=this.channel;this.channel=null;this.key=null;this.syncPolling();this.canInput=false;this.terminal.options.disableStdin=true;this.terminal.reset();if(channel)await this.tool('panel_terminal_close',{channelID:channel.channelID}).catch(()=>{});}
 async dispose(){document.removeEventListener('visibilitychange',this.visibilityChanged);this.selection?.dispose();this.subscription.dispose();this.observer.disconnect();this.placeholder?.dispose();await this.detach();this.terminal.dispose();}
}
