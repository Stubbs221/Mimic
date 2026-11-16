//
//  panel-visibility.ts
//  Mimic Web
//
//  Created by Василий Маслов on 15.11.2026.

// Embedded desktop views can stay mounted while the host hides their tab.
let hostVisible=true;
export function panelIsHidden(){return !hostVisible||document.hidden;}
export function setPanelHostVisible(visible:boolean){
 if(hostVisible===visible)return;
 hostVisible=visible;
 document.dispatchEvent(new Event('visibilitychange'));
}
