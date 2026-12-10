// Created by Василий Маслов on 13.10.2026.
import type {SimulatorDelivery} from './simulator-connection';
/** The existing delivery metadata can omit native identity when connected to an older app. */
export type MimicDelivery = SimulatorDelivery;

/** Settings show the running native app's identity, even when an older helper is connected. */
export class MimicAbout {
 readonly host=document.createElement('section');
 private readonly version=document.createElement('p');
 constructor(private readonly t:(key:string)=>string){
  this.host.className='mimic-about';this.host.setAttribute('aria-label',t('settings.about.title'));
  const heading=document.createElement('h2'),author=document.createElement('p');
  heading.textContent=t('settings.about.title');
  this.version.className='mimic-about-version';
  author.textContent=t('settings.about.author');
  this.host.append(heading,this.version,author);this.update();
 }
 update(delivery?:MimicDelivery){
  const version=delivery?.native?.version,build=delivery?.native?.build;
  // The running native version can legitimately outpace the connected helper.
  const installedVersion=typeof version==='string'?version.trim():'';
  const installedBuild=typeof build==='string'?build.trim():'';
  this.version.textContent=installedVersion
   ?this.t('settings.about.version').replace('{version}',installedVersion).replace('{build}',installedBuild||'—')
   :this.t('settings.about.unavailable');
 }
}
