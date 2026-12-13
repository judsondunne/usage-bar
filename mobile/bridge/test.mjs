import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,rm,readFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {eligibleAlerts,normalizeClaude,normalizeCodex,ask} from './usage.mjs';
import {createBridge} from './server.mjs';
const clock=Date.parse('2026-12-13T12:00:00Z');
const window=(used=40,offset=1800000)=>({id:'fiveHour',label:'5h',usedPercent:used,resetsAt:new Date(clock+offset).toISOString(),durationSeconds:18000});
const provider=(used=40,patch={})=>({id:'claude',name:'Claude',status:'ok',updatedAt:new Date(clock).toISOString(),windows:[window(used)],...patch});
const secret='a'.repeat(64), token='f'.repeat(64);

test('uses provider limits, never API billing or estimated usage',()=>{
 assert.equal(normalizeClaude({rate_limits:{five_hour:{utilization:12,resets_at:'2026-12-13T14:00:00Z'}}})[0].usedPercent,12);
 assert.equal(normalizeCodex({rateLimits:{primary:{usedPercent:80,resetsAt:(clock+60000)/1000,windowDurationMins:300}}})[0].durationSeconds,18000);
 assert.throws(()=>normalizeClaude({subscription_type:null,rate_limits:null}));
 assert.throws(()=>normalizeClaude({rate_limits:{five_hour:{utilization:NaN,resets_at:'tomorrow'}}}));
 assert.throws(()=>normalizeCodex({rateLimits:{primary:{usedPercent:10,resetsAt:1}}}));
});
test('alerts require fresh, verified unused quota before reset',()=>{
 assert.equal(eligibleAlerts(provider(),clock).length,1);
 assert.equal(eligibleAlerts(provider(100),clock).length,0);
 assert.equal(eligibleAlerts(provider(80),clock).length,1);
 assert.equal(eligibleAlerts(provider(81),clock).length,1);
 assert.equal(eligibleAlerts(provider(99.9),clock).length,1);
 assert.equal(eligibleAlerts(provider(10,{status:'unavailable'}),clock).length,0);
 assert.equal(eligibleAlerts(provider(10,{updatedAt:new Date(clock-301000).toISOString()}),clock).length,0);
 assert.equal(eligibleAlerts(provider(10,{windows:[window(10,0)]}),clock).length,0);
 assert.equal(eligibleAlerts(provider(10,{windows:[window(10,3600001)]}),clock).length,0);
 const weekly={...window(20,86400000),id:'weekly',label:'Week',durationSeconds:604800};
 assert.equal(eligibleAlerts(provider(20,{windows:[weekly]}),clock).length,1);
});
async function fixture(t,options={}){
 const directory=await mkdtemp(join(tmpdir(),'usagebar-test-'));t.after(()=>rm(directory,{recursive:true,force:true}));
 let fail=false,used=40;const sent=[];
 const push={configured:true,send:async(...args)=>{sent.push(args);return {status:200,definitive:true};}};
 const bridge=await createBridge({directory,secret,providers:['claude'],now:()=>clock,
  collector:async()=>{if(fail)throw Error('private details must not be returned');return [window(used)];},push,...options});
 await new Promise(resolve=>bridge.server.listen(0,'127.0.0.1',resolve));
 t.after(()=>{bridge.server.closeAllConnections();bridge.server.close();});
 const base=`http://127.0.0.1:${bridge.server.address().port}`;
 const request=(path,body,auth=secret,method=body?'POST':'GET')=>fetch(base+path,{method,headers:{authorization:`Bearer ${auth}`,'content-type':'application/json'},body:body?JSON.stringify(body):undefined});
 return {...bridge,directory,sent,request,setFailure:()=>{fail=true},setUsed:v=>{used=v}};
}
test('private feed rejects wrong keys and validates registration',async t=>{
 const f=await fixture(t);
 assert.equal((await f.request('/v1/usage',null,'wrong')).status,401);
 assert.equal((await f.request('/v1/devices',{token:'not-a-token',kind:'alerts',environment:'sandbox'})).status,400);
 await f.poll();const data=await (await f.request('/v1/usage')).json();
 assert.equal(data.providers[0].windows[0].usedPercent,40);
 assert(!JSON.stringify(data).includes(secret));
});
test('one accepted alert per reset survives process restarts',async t=>{
 const f=await fixture(t);
 await f.request('/v1/devices',{token,kind:'alerts',environment:'sandbox'});
 await f.poll();await f.poll();assert.equal(f.sent.length,1);
 const restored=await createBridge({directory:f.directory,secret,providers:['claude'],collector:async()=>[window()],now:()=>clock,
  push:{configured:true,send:async()=>{assert.fail('Duplicate push after restart')}}});
 await restored.poll();
});
test('uncertain APNs result is not blindly resent',async t=>{
 const f=await fixture(t,{push:{configured:true,send:async()=>({status:0,definitive:false})}});
 await f.request('/v1/devices',{token,kind:'alerts',environment:'sandbox'});await f.poll();
 const state=JSON.parse(await readFile(join(f.directory,'state.json'),'utf8'));
 assert.equal(Object.values(state.alerts)[0].state,'uncertain');
});
test('old cached percentages never trigger fresh alerts',async t=>{
 const f=await fixture(t);await f.poll();f.setFailure();
 await f.request('/v1/devices',{token,kind:'alerts',environment:'sandbox'});await f.poll();
 assert.equal(f.sent.length,0);assert.equal(f.getSnapshot().providers[0].status,'unavailable');
 assert.equal(f.getSnapshot().providers[0].windows[0].usedPercent,40);
});
test('full allowance consumption suppresses reset alert',async t=>{
 const f=await fixture(t);f.setUsed(100);
 await f.request('/v1/devices',{token,kind:'alerts',environment:'sandbox'});await f.poll();assert.equal(f.sent.length,0);
});
test('official CLI transport works without closing input early',async()=>{
 const code=`let b='';process.stdin.on('data',d=>{b+=d;if(b.includes('\\n'))setTimeout(()=>console.log(JSON.stringify({id:7,result:{ok:true}})),30)});`;
 const result=await ask(process.execPath,['-e',code],[{id:7}],e=>e.id===7?e.result:undefined,{timeout:2000});
 assert.equal(result.ok,true);
});
test('CLI timeouts fail closed',async()=>{
 await assert.rejects(ask(process.execPath,['-e','setTimeout(()=>{},5000)'],[{}],()=>undefined,{timeout:50}),/timed out/);
});

test('disconnect revokes only the selected phone tokens',async t=>{
 const f=await fixture(t);const other='b'.repeat(64);
 for(const deviceToken of [token,other])await f.request('/v1/devices',{token:deviceToken,kind:'alerts',environment:'sandbox'});
 assert.equal((await f.request('/v1/devices',{tokens:[token]},secret,'DELETE')).status,200);
 await f.poll();assert.equal(f.sent.length,1);assert.equal(f.sent[0][0].token,other);
});
