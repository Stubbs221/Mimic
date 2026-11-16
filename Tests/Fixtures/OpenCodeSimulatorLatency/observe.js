// Created by Василий Маслов on 15.11.2026.
(() => {
 const source = 'mimic-latency-fixture';
 const groups = ['tap', 'drag', 'wheel', 'text'];
 const samples = groups.map(() => []);
 const misses = [0, 0, 0, 0];
 const pending = new Map();
 const videoStages = new Map();
 const output = document.createElement('output');
 output.style.cssText = 'position:fixed;bottom:2px;left:4px;z-index:900000;background:#28183a;color:white;padding:4px 8px;font:11px system-ui;pointer-events:none;max-width:96%;';
 document.body.append(output);
 let marks, pointer, format, lastWheel = -Infinity, lastRead = 0, copies = 0;
 let clockOffset, bestRTT = Infinity, error = '';

 function quantile(values, p) {
  const sorted = values.filter(Number.isFinite).sort((a,b) => a-b);
  return sorted.length ? sorted[Math.ceil(sorted.length*p)-1].toFixed(1) : '—';
 }
 function summary() {
  const parts = groups.map((name, i) => {
   const rows = samples[i];
   return name+' '+rows.length+'/'+misses[i]+' p50='+quantile(rows.map(row=>row.draw),.5)+
    ' p95='+quantile(rows.map(row=>row.draw),.95);
  });
  const wheel = samples[2];
  const stages = ['downSent','moveSent','followupSent','iosDown','iosMove','iosTrigger','iosOffset',
   'downDelivery','moveDelivery','inputQueue','pan','dispatchToOffset','captureWait','capture','video'];
  const video = ['iosOffset','captureWait','capture','arrivalWait','replyWait','bridgeOut','readyToDecode','decode','paintWait','video'];
  const canvas = document.querySelector('.simulator-video:not([hidden])');
  output.textContent = 'Mimic latency '+(format??'waiting')+' '+(canvas?.dataset.videoTransport??'')+' '+parts.join(' | ')+
   ' | wheel trace '+wheel.filter(row=>Number.isFinite(row.iosOffset)).length+
   ' stage p50 '+stages.map(key=>key+'='+quantile(wheel.map(row=>row[key]),.5)).join(' ')+
   ' | clock RTT='+quantile([bestRTT],.5)+(error?' '+error:'')+
   ' | video p50/p95 '+video.map(key=>key+'='+quantile(wheel.map(row=>row[key]),.5)+'/'+quantile(wheel.map(row=>row[key]),.95)).join(' ');
 }
 setInterval(() => {
  for (const [i,item] of pending) {
   if (performance.now()-item.at>2400) {
    pending.delete(i);
    misses[i]++;
   }
  }
  summary();
 }, 220);

 function frameStages(timestamp) {
  if (!videoStages.has(timestamp)) {
   if (videoStages.size>=256) videoStages.delete(videoStages.keys().next().value);
   videoStages.set(timestamp,{});
  }
  return videoStages.get(timestamp);
 }

 function updateClock(started, ended, requestMicros, serverMicros) {
  const bridgeRTT = ended-started-(serverMicros-requestMicros)/1000;
  if (Number.isFinite(bridgeRTT) && bridgeRTT>=0 && bridgeRTT<bestRTT) {
   bestRTT = bridgeRTT;
   clockOffset = (requestMicros+serverMicros)/2000-(started+ended)/2;
  }
 }

 window.WebSocket = new Proxy(WebSocket,{
  construct(target,args,type) {
   const socket = Reflect.construct(target,args,type);
   if (!/^ws:\/\/127\.0\.0\.1:\d+\/?$/.test(String(args[0]))) return socket;
   socket.addEventListener('message',({data})=>{
    const arrived = performance.now();
    if (data instanceof ArrayBuffer && data.byteLength>=27) {
     const stamp = Number(new DataView(data).getBigUint64(9));
     frameStages(stamp).arrived = arrived;
    } else if (typeof data==='string') {
     try {
      const {pong,serverMicros} = JSON.parse(data);
      updateClock(pong,arrived,serverMicros,serverMicros);
     } catch {}
    }
   });
   return socket;
  }
 });

 // Hook WebCodecs before the bundled module runs. Keep the original decoder
 // and paint path, retaining only numerical phases for a bounded frame history.
 const decode = VideoDecoder.prototype.decode;
 VideoDecoder.prototype.decode = function(chunk) {
  frameStages(chunk.timestamp).submitted = performance.now();
  return decode.call(this,chunk);
 };
 window.VideoDecoder = new Proxy(VideoDecoder,{
  construct(target,[init],type) {
   return Reflect.construct(target,[{...init,output(frame) {
    frameStages(frame.timestamp).decoded = performance.now();
    init.output(frame);
   }}],type);
  }
 });

 function scrollTimes(pixels, layout, width, height, y, capture, at, captureHost) {
  const pitch = width*6/402;
  const x = (width-52*pitch)/2;
  const period = 2**24;
  const stamp = t => capture+((t-captureHost+period/2)%period+period)%period-period/2-at;
  const times = [];
  for (let row=0; row<3; row++) {
   const py = Math.floor(height*(290+row*8)/874)-y;
   let word = 0;
   for (let col=0; col<52; col++) {
    const offset = layout.offset+py*layout.stride+Math.floor(x+(col+.5)*pitch)*4;
    const luma = pixels[offset];
    if (luma>50 && luma<205) return;
    word = word*2+Number(luma>=205);
   }
   if (Math.floor(word/2**48)!==0b1011) return;
   times.push(stamp(Math.floor(word/period)%period),stamp(word%period));
  }
  const [iosDown,iosMove,event,iosTrigger,dragging,iosOffset] = times;
  const captured = capture-at;
  if (iosDown<-2 || iosMove<iosDown || iosTrigger<iosMove || iosOffset<Math.max(dragging,iosTrigger) ||
      dragging<iosMove || iosOffset>captured+2 || event>iosMove+2 || iosMove-event>300) return;
  return {iosDown,iosMove,iosTrigger,iosOffset,inputQueue:iosMove-event,pan:iosOffset-iosMove,
   dispatchToOffset:iosOffset-iosTrigger,captureWait:captured-iosOffset};
 }

 // The temporary preload records only monotonic timing, phase and small numeric RPC metadata.
 window.addEventListener('message', ({source:sender,data}) => {
  if (sender!==window || data?.source!==source) return;
  const {started, ended, serverMicros, requestMicros=serverMicros, frames, phase, gesture, paired, firstDistance} = data;
  if (!Number.isFinite(started)) return;
  const elapsed = ended-started;
  updateClock(started,ended,requestMicros,serverMicros);
  for (const timestamp of frames??[]) {
   const frame = frameStages(timestamp);
   if (frame.arrived===undefined) {
    frame.replied = serverMicros/1000;
    frame.arrived = ended;
   }
  }
  const wheel = pending.get(2);
  if (!wheel || started<wheel.at || elapsed<0) return;
  if (phase==='down' && wheel.gesture===undefined) wheel.gesture = gesture;
  if (wheel.gesture!==gesture) return;
  if (phase==='down') {
   wheel.downSent = started-wheel.at;
   if (paired) {
    wheel.moveSent = wheel.downSent;
    wheel.firstDistance = firstDistance;
    wheel.paired = true;
   }
   if (Number.isFinite(ended)) wheel.downAck = ended-wheel.at;
  }
  if (phase==='move' && (wheel.moveSent===undefined || wheel.moveSent===started-wheel.at)) {
   wheel.moveSent = started-wheel.at;
   if (Number.isFinite(ended)) wheel.moveAck = ended-wheel.at;
  }
  if (phase==='move' && wheel.paired && wheel.followupSent===undefined) wheel.followupSent = started-wheel.at;
 });
 const begin = (i,e) => {
  if (e.isTrusted && marks && !pending.has(i)) pending.set(i,{at:e.timeStamp,previous:marks[i]});
 };
 const surface = e => e.target instanceof HTMLElement && e.target.closest('.sim-surface');
 function yIn(e, el) {
  const rect = el.getBoundingClientRect();
  return (e.clientY-rect.y)/rect.height;
 }
 document.addEventListener('pointerdown', e => {
  const el = surface(e);
  if (el && e.button===0 && yIn(e,el)>.275 && yIn(e,el)<.43) {
   pointer = {id:e.pointerId,x:e.clientX,y:e.clientY,moved:false};
  }
 }, true);
 document.addEventListener('pointermove', e => {
  if (pointer?.id===e.pointerId && !pointer.moved && Math.hypot(e.clientX-pointer.x,e.clientY-pointer.y)>1) {
   pointer.moved = true;
   begin(1,e);
  }
 }, true);
 document.addEventListener('pointerup', e => {
  if (pointer?.id!==e.pointerId) return;
  if (!pointer.moved) begin(0,e);
  pointer = undefined;
 }, true);
 document.addEventListener('pointercancel', () => {pointer=undefined;}, true);
 document.addEventListener('wheel', e => {
  const el = surface(e);
  if (!el || yIn(e,el)<.455 || yIn(e,el)>.592 || !e.deltaY || e.ctrlKey) return;
  if (e.timeStamp-lastWheel>260) begin(2,e);
  lastWheel = e.timeStamp;
 }, true);
 document.addEventListener('input', e => {
  if (e.target instanceof HTMLInputElement && e.target.classList.contains('sim-keyboard') && e.target.value) begin(3,e);
 }, true);

 // The production draw still runs first. Read only the marker row asynchronously
 // from a clone of that same decoded frame, with up to three reads in flight.
 const draw = CanvasRenderingContext2D.prototype.drawImage;
 CanvasRenderingContext2D.prototype.drawImage = function(frame,...args) {
  draw.call(this,frame,...args);
  if (!this.canvas.classList.contains('simulator-video') || this.canvas.hidden ||
      !(frame instanceof VideoFrame) || (marks&&!pending.size&&format===frame.visibleRect.width+'×'+frame.visibleRect.height) || copies>=3) return;
  const painted = performance.now();
  const frameTimestamp = frame.timestamp/1000;
  const timing = frameStages(frame.timestamp);
  const capture = frameTimestamp-clockOffset;
  const {width,height} = frame.visibleRect;
  const y = Math.floor(height*141/874/2)*2;
  const readHeight = pending.has(2) ? Math.ceil((height*310/874-y)/2)*2 : 2;
  const pixels = new Uint8Array(width*readHeight*4);
  const clone = frame.clone();
  copies++;
  void clone.copyTo(pixels,{format:'RGBA',rect:{x:0,y,width,height:readHeight}}).then(layout=>{
   if (painted<lastRead) return;
   lastRead = painted;
   const colors = groups.map((_,i) => {
    const offset = layout[0].offset+Math.round(width*(i+1)/5)*4;
    const [r,g,b] = pixels.subarray(offset,offset+3);
    if (g>110 && r<115 && g>r+55) return 1;
    if (r>120 && g<120 && b>65) return 0;
    return null;
   });
   if (colors.includes(null)) {
    marks = undefined;
    return;
   }
   const newFormat = width+'×'+height;
   if (format && format!==newFormat) {
    pending.clear();
    for (const group of samples) group.length=0;
    misses.fill(0);
   }
   format = newFormat;
   for (const [i,item] of pending) {
    // A changed older capture must not be attributed to newly arrived input.
    if (painted<item.at || capture<item.at-2 || colors[i]===item.previous) continue;
    if (i===2 && (!Number.isFinite(item.moveSent) || capture<item.at+item.moveSent-2)) continue;
    const {at,previous,gesture,...stages} = item;
    const trace = i===2 && readHeight>2 ? scrollTimes(pixels,layout[0],width,height,y,capture,at,frameTimestamp) : undefined;
    if (trace) {
     trace.downDelivery = trace.iosDown-stages.downSent;
     trace.moveDelivery = trace.iosMove-stages.moveSent;
    }
    samples[i].push({...stages,...trace,draw:painted-at,capture:capture-at,video:painted-capture,
     arrivalWait:timing.arrived-capture,replyWait:timing.replied-frameTimestamp,bridgeOut:timing.arrived-(timing.replied-clockOffset),
     readyToDecode:timing.submitted-timing.arrived,decode:timing.decoded-timing.submitted,paintWait:painted-timing.decoded});
    pending.delete(i);
   }
   marks = colors;
   error = '';
  }).catch(e=>{error=String(e).slice(0,120);}).finally(()=>{copies--;clone.close();});
 };
 summary();
})();
