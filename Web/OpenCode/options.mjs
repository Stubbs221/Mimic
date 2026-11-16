//
//  options.mjs
//  Mimic OpenCode
//
//  Created by Василий Маслов on 15.11.2026.
export const defaultAppPath='/Applications/Mimic.app';
export const supportedDesktop='2.3.0';

export function appPath(options) {
 const value=options?.appPath??defaultAppPath;
 if(typeof value!=='string'||!value.startsWith('/')||!value.endsWith('.app')||value.includes('\0'))throw new Error('Invalid Mimic application path');
 return value;
}
