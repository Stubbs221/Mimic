#!/usr/bin/env python3
# Created by Василий Маслов on 15.11.2026.
"""Prepare an instrumented copy of the installed panel in a temporary folder."""
import pathlib
import shutil
import sys

source = pathlib.Path(sys.argv[1]).resolve() / 'Contents'
out = pathlib.Path(sys.argv[2]).resolve()
if not out.is_relative_to(pathlib.Path('/private/tmp')) or out.suffix != '.app':
    raise SystemExit('Use a disposable .app path inside /private/tmp')
if out.exists() and not (out / '.mimic-latency-fixture').is_file():
    raise SystemExit('Refusing to replace an existing application')
out.mkdir(exist_ok=True)
(out / '.mimic-latency-fixture').touch()
resources = out / 'Contents/Resources'
bundle = resources / 'Mimic_MimicMCP.bundle'
bundle.mkdir(parents=True, exist_ok=True)
original = source / 'Resources/Mimic_MimicMCP.bundle'
shutil.copyfile(original / 'open-code-helper.cjs', bundle / 'open-code-helper.cjs')
helpers = out / 'Contents/Helpers'
if not helpers.is_symlink():
    helpers.symlink_to(source / 'Helpers', target_is_directory=True)
elif helpers.resolve() != source / 'Helpers':
    raise SystemExit('The fixture already points to another installed helper')
shutil.copytree(source / 'Resources/OpenCodePlugin', resources / 'OpenCodePlugin', dirs_exist_ok=True)
panel = (original / 'panel.html').read_text()
observer = pathlib.Path(__file__).with_name('observe.js').read_text()
if panel.count('</body>') != 1:
    raise SystemExit('Unexpected packaged HTML')
(bundle / 'panel.html').write_text(panel.replace('</body>', '<script>'+observer+'</script></body>'))
preload = (original / 'open-code-preload.cjs').read_text()
needle = "call:(name,args)=>ipcRenderer.invoke('mimic:tool',name,args),"
replacement = """call:(name,args)=>{
 const started=performance.now();
 const operation=name==='simulator_ui_observe'?args?.operation:undefined;
 const event=operation==='simulator_ui_input_event'?args.event:undefined;
 const timing=event&&(event.phase==='down'||event.phase==='move')
  ? {source:'mimic-latency-fixture',phase:event.phase,gesture:event.gestureID,paired:!!event.firstMove,
    firstDistance:event.firstMove?Math.hypot(event.firstMove.x-event.x,event.firstMove.y-event.y):undefined,started} : undefined;
 if(timing)window.postMessage(timing,'*');
 return ipcRenderer.invoke('mimic:tool',name,args).then(result=>{
  const ended=performance.now();
  if(timing)window.postMessage({...timing,ended},'*');
  if(operation==='simulator_ui_video_poll'){
   const video=result?._meta?.['mimic/simulator'];
   const serverMicros=video?.serverMicros;
   if(Number.isFinite(serverMicros)){
    const frames=(video.packets??[]).map(encoded=>{
     const header=atob(encoded.slice(0,24));
     let timestamp=0;
     for(let index=9;index<17;index++)timestamp=timestamp*256+header.charCodeAt(index);
     return timestamp;
    });
    window.postMessage({
     source:'mimic-latency-fixture',started,ended,serverMicros,requestMicros:video.requestMicros,frames
    },'*');
   }
  }
  return result;
 });
},"""
if preload.count(needle) != 1:
    raise SystemExit('Unexpected packaged preload')
(bundle / 'open-code-preload.cjs').write_text(preload.replace(needle, replacement))
print(resources / 'OpenCodePlugin')
