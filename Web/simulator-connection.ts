//
//  simulator-connection.ts
//  MimicPanel
//
//  Created by Василий Маслов on 29.10.2026.
export type ConnectionPhase='idle'|'loadingDevices'|'needsWorkspace'|'workspaceSelection'|'ready'|'queued'|'connect'|'authorize'|'startSession'|'capture'|'viewing'|'error';
export type DeliveryIdentity={version?:unknown;build?:unknown;toolSchemaRevision?:unknown};
export type SimulatorDelivery={native?:DeliveryIdentity|null;helper?:DeliveryIdentity|null;compatibility?:string;helperFreshness?:string}|null;

/** Delivery health never claims that the Apple session or video stream failed. */
export function helperHealth(delivery?:SimulatorDelivery){
 if(delivery?.compatibility==='incompatible')return'incompatible';
 if(delivery?.helperFreshness==='outdated')return'outdated';
 const n=delivery?.native,h=delivery?.helper;
 if(n&&h&&typeof n.version==='string'&&typeof h.version==='string'&&typeof n.build==='string'&&typeof h.build==='string'&&(n.version!==h.version||n.build!==h.build))return'outdated';
 return delivery?.helperFreshness==='current'?'current':'unknown';
}
export function phaseKey(phase:ConnectionPhase){return 'sim.connection.'+phase;}

/** Restore a selection only; discovery must never attach or boot a device. */
export function preferredDevice(devices:{id:string;state:string}[],saved?:string|null){
 if(saved)return devices.find(d=>d.id.toLowerCase()===saved.toLowerCase())?.id??saved;
 const booted=devices.filter(d=>d.state==='Booted');return booted.length===1?booted[0].id:null;
}
