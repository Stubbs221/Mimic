// Created by Василий Маслов on 04.10.2026.
import { build } from 'esbuild';
import { readFile, writeFile, readdir } from 'node:fs/promises';
const result = await build({entryPoints:['panel.ts'],bundle:true,write:false,format:'iife',target:'es2022',minify:true,legalComments:'inline'});
const strings = JSON.parse(await readFile('ru.json','utf8'));
const title = strings.title.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;');
const tokens = JSON.parse(await readFile('../Sources/MimicCore/Resources/panel-design-tokens.json','utf8'));
const variables = values => Object.entries(values).map(([key,value])=>`--mimic-${key}:${typeof value === "number" ? value + (key.endsWith("MS") ? "ms" : key.endsWith("Percent") ? "%" : "px") : value}`).join(';');
const light = variables(tokens.palettes.light), dark = variables(tokens.palettes.dark);
const feedback=Object.entries(tokens.states).map(([key,value])=>`--mimic-${key}:${value}`).join(';');
const retroPalettes=Object.entries(tokens.retroPalettes).map(([appearance,palette])=>`:root[data-appearance="${appearance}"]{${variables(palette)}}`).join('');
const previewColors = Object.entries({tileGrid:tokens.palettes.light,...tokens.retroPalettes}).map(([appearance,palette]) =>
 `.appearance-miniature[data-preview-appearance="${appearance}"]{${['paper','surface','ink','line'].map(role=>`--preview-${role}:${palette[role]}`).join(';')}}`).join('');
const motion = tokens.motion;
const motionCSS = `--motion-disclosure:${motion.disclosureMS}ms;--motion-progress:${motion.progressMS}ms;--motion-exit:${motion.exitMS}ms;--motion-ease:cubic-bezier(${motion.easeOut});--motion-geometry-ease:cubic-bezier(${motion.geometryCurve});--motion-drag-geometry:${motion.dragGeometryMS}ms`;
const tokenCSS = `:root{${light};${variables(tokens.metrics)};${feedback};${motionCSS}}:root[data-theme="dark"]{${dark}}@media(prefers-color-scheme:dark){:root:not([data-theme="light"]){${dark}}}`;
// Keep approved Figma vectors local while the MCP resource remains one self-contained document.
const icons = await Promise.all(['branch','chevron','plus','history','gear'].map(async name=>`--mimic-icon-${name}:url("data:image/svg+xml;base64,${(await readFile(`assets/chrome/${name}.svg`)).toString('base64')}")`));
for (const name of ['usage-flame','usage-sparkles']) {
 const asset=await readFile(`assets/chrome/${name}.png`);
 icons.push(`--mimic-icon-${name}:url("data:image/png;base64,${asset.toString('base64')}")`);
}
const retroFiles=await readdir('assets/retro');
const retroCSS=await Promise.all(['win95','xp'].map(async theme=>{
 const variables=await Promise.all(retroFiles.filter(name=>name.startsWith(theme+'-')).map(async name=>{
  const key=name.slice(theme.length+1,-4),token=key==='top-contour'?key:['folder','build','screen','list'].includes(key)?'icon-'+key:'caption-'+key;
  return `--retro-${token}:url("data:image/svg+xml;base64,${(await readFile('assets/retro/'+name)).toString('base64')}")`;
 }));
 return `:root[data-appearance=${theme==='win95'?'windows95':'windowsXP'}]{${variables.join(';')}}`;
}));
// Native and Codex use identical process-local font assets, including Cyrillic.
const retroFonts=Object.fromEntries(await Promise.all(['regular','bold'].map(async style=>[style,(await readFile(`../Sources/Mimic/Resources/mimic-win95-${style}.ttf`)).toString('base64')])));
const themes=await Promise.all(['retro-common','windows95','windows-xp'].map(async name=>(await readFile('themes/'+name+'.css','utf8')).replaceAll('mimic-win95-regular.ttf',`data:font/ttf;base64,${retroFonts.regular}`).replaceAll('mimic-win95-bold.ttf',`data:font/ttf;base64,${retroFonts.bold}`)));
const css = tokenCSS + retroPalettes + previewColors + '\n:root{' + icons.join(';') + '}\n' + await readFile('panel.css','utf8') + '\n' + await readFile('ui-kit.css','utf8') + '\n' + themes.join('\n') + '\n' + retroCSS.join('\n') + '\n' + await readFile('node_modules/@xterm/xterm/css/xterm.css','utf8');
const js = result.outputFiles[0].text.replaceAll('</script','<\\/script');
await writeFile('../Sources/MimicMCP/Resources/panel.html', `<!-- Created by Василий Маслов on 05.10.2026. -->\n<!doctype html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${title}</title><style>${css}</style></head><body><main id="app" aria-busy="true"></main><script>${js}</script></body></html>`);

// OpenCode's desktop host evaluates one CommonJS bundle with its own Electron and Solid modules.
const openCodeResources='../Sources/MimicMCP/Resources';
for(const entry of ['gui','server','helper']){
 const commonJS=entry!=='server';
 const bundle=await build({
  entryPoints:[`OpenCode/${entry}.mjs`],bundle:true,write:false,format:commonJS?'cjs':'esm',platform:'node',target:'node22',
  external:['@opencode/plugin/gui','effect','solid-js','electron'],minify:true,legalComments:'inline',
  banner:{js:'// Created by Василий Маслов on 15.11.2026.'+(commonJS?'':"\nimport {createRequire} from 'node:module'; const require=createRequire(import.meta.url);")}
 });
 await writeFile(`${openCodeResources}/open-code-${entry}.${commonJS?'cjs':'mjs'}`,bundle.outputFiles[0].text);
}
for(const [source,name] of [['preload.cjs','open-code-preload.cjs'],['plugin.json','open-code-package.json']]){
 await writeFile(`${openCodeResources}/${name}`,await readFile(`OpenCode/${source}`));
}
