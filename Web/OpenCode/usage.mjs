//
//  usage.mjs
//  Mimic OpenCode
//
//  Created by Василий Маслов on 15.11.2026.
import { createHash } from 'node:crypto';

const text={type:'string'};
export const usageRPC={id:'mimic',events:{},methods:{usage:{
 errors:{},
 input:{type:'object',additionalProperties:false},
 output:{type:'object',properties:{account:text,plan:text,windows:{type:'array',items:{
  type:'object',properties:{period:{enum:['session','weekly']},usedPercent:{type:'integer'},resetsAt:{type:'integer'}},
  required:['period','usedPercent']
 }}},required:['windows']}
}}};

function windowPeriod(limit) {
 if(limit.type!=='CREDIT_LIMIT'&&limit.type!=='TOKENS_LIMIT')return undefined;
 if(limit.unit===3&&limit.number===5)return 'session';
 if((limit.unit===1||limit.unit===4)&&limit.number===7)return 'weekly';
 if(limit.type==='TOKENS_LIMIT'&&limit.unit===undefined&&limit.number===undefined)return 'session';
}

export async function codingPlanCredential(ctx) {
 const active=await ctx.integration.connection.active('zai-coding-plan');
 if(!active)return undefined;
 const credential=await ctx.integration.connection.resolve(active);
 return credential?.type==='key'&&credential.key?{key:credential.key}:undefined;
}

/** Only the official Z.ai Personal quota source receives the OpenCode credential. */
export async function readUsage(ctx,signal) {
 const credential=await codingPlanCredential(ctx);
 if(!credential)return {windows:[]};
 const response=await fetch('https://api.z.ai/api/monitor/usage/quota/limit',{
  headers:{Authorization:credential.key,Accept:'application/json'},
  redirect:'error',signal:AbortSignal.any([signal,AbortSignal.timeout(10000)])
 });
 if(!response.ok)return {windows:[]};
 const {data}=await response.json();
 const windows=new Map();
 for(const limit of Array.isArray(data?.limits)?data.limits:[]){
  const period=windowPeriod(limit);
  if(!period||!Number.isFinite(limit.percentage)||limit.percentage<0||limit.percentage>100)continue;
  const value={period,usedPercent:Math.round(limit.percentage)};
  if(Number.isSafeInteger(limit.nextResetTime)&&limit.nextResetTime>0)value.resetsAt=limit.nextResetTime;
  windows.set(period,value);
 }
 const next=await codingPlanCredential(ctx);
 if(next?.key!==credential.key)return {windows:[]};
 return {account:createHash('sha256').update(credential.key).digest('hex'),windows:[...windows.values()],
  ...(typeof data?.planName==='string'?{plan:data.planName.slice(0,80)}:{})
 };
}
