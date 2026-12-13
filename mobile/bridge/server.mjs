import http from 'node:http';
import { timingSafeEqual, createHash, randomUUID } from 'node:crypto';
import { mkdir, readFile, writeFile, rename } from 'node:fs/promises';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { collect, eligibleAlerts } from './usage.mjs';
import { APNs } from './apns.mjs';

export async function createBridge({directory,secret,providers=['claude','codex'],collector=collect,push,now=Date.now}) {
  if (!secret || secret.length < 32) throw new Error('Set a random BRIDGE_TOKEN of at least 32 characters');
  if (!providers.length || new Set(providers).size !== providers.length || providers.some(p=>!['claude','codex'].includes(p))) throw new Error('Unsupported provider');
  await mkdir(directory,{recursive:true,mode:0o700});
  const path=resolve(directory,'state.json');
  let state={snapshot:{schemaVersion:1,generatedAt:new Date(now()).toISOString(),providers:[]},devices:[],alerts:{},lastWidgetPush:0};
  try {state=JSON.parse(await readFile(path,'utf8'));} catch(error) {if(error.code!=='ENOENT')throw new Error('Bridge state unreadable; refusing to reset notification history');}
  let writing=Promise.resolve();
  function persist() {
    const bytes=JSON.stringify(state);
    writing=writing.catch(()=>{}).then(async()=>{const tmp=path+'.tmp';await writeFile(tmp,bytes,{mode:0o600});await rename(tmp,path);});
    return writing;
  }
  const fingerprint = s=>createHash('sha256').update(s).digest('hex');
  let polling=false;
  async function poll() {
    if (polling) return; polling=true;
    try {
      const before=JSON.stringify(state.snapshot.providers.map(p=>({id:p.id,status:p.status,windows:p.windows})));
      const next=[];
      for(const id of providers){
        const old=state.snapshot.providers.find(p=>p.id===id);
        try {
          const windows=await collector(id);
          next.push({id,name:id==='claude'?'Claude':'Codex',status:'ok',updatedAt:new Date(now()).toISOString(),windows});
        } catch {
          next.push({id,name:id==='claude'?'Claude':'Codex',status:'unavailable',updatedAt:old?.updatedAt ?? null,
            windows:old?.windows ?? [],message:'Usage could not be checked. Sign in on the bridge or try again.'});
        }
      }
      state.snapshot={schemaVersion:1,generatedAt:new Date(now()).toISOString(),providers:next};
      await persist();
      if(!push?.configured)return;
      for(const provider of next)for(const window of eligibleAlerts(provider,now()))for(const device of [...state.devices].filter(d=>d.kind==='alerts')){
        const key=fingerprint(`${provider.id}:${window.id}:${window.resetsAt}:${device.token}`);
        if(state.alerts[key])continue;
        const id=randomUUID();
        // Write intent before sending; uncertain outcomes never cause duplicate alerts after restart.
        state.alerts[key]={state:'sending',at:now(),apnsId:id};await persist();
        let result;try {result=await push.send(device,{aps:{alert:{title:`${provider.name}: use it before reset`,
          body:`${100-window.usedPercent < 1 ? "Less than 1" : Math.round(100-window.usedPercent)}% of your ${window.label==='Week'?'weekly':'5-hour'} allowance is still unused. Resets in ${Math.max(1,Math.ceil((Date.parse(window.resetsAt)-now())/60000))} minutes.`},sound:'default',
          'thread-id':'usage-reset'},provider:provider.id}, {id,collapseId:key});}catch {result={status:0,definitive:false};}
        if(result.status===200)state.alerts[key].state='accepted';
        else if(!result.definitive)state.alerts[key].state='uncertain';
        else {delete state.alerts[key];if([400,410].includes(result.status))state.devices=state.devices.filter(d=>d!==device);}
        await persist();
      }
      const after=JSON.stringify(next.map(p=>({id:p.id,status:p.status,windows:p.windows})));
      if(before!==after && now()-state.lastWidgetPush>=900000){
        state.lastWidgetPush=now();await persist();
        for(const device of [...state.devices].filter(d=>d.kind==='widgets')){
          try {const result=await push.send(device,{aps:{'content-changed':true}},{widget:true,collapseId:'usage-widget'});
            if([400,410].includes(result.status)){state.devices=state.devices.filter(d=>d!==device);await persist();}
          }catch{}
        }
      }
      const cutoff=now()-14*86400000;
      for(const [k,v] of Object.entries(state.alerts))if(v.at<cutoff)delete state.alerts[k];
      await persist();
    } finally {polling=false;}
  }
  const server=http.createServer(async(req,res)=>{
    const reply=(status,value)=>{res.writeHead(status,{'content-type':'application/json','cache-control':'no-store','x-content-type-options':'nosniff'});res.end(JSON.stringify(value));};
    if(req.method==='GET'&&req.url==='/health')return reply(200,{ok:true});
    const sent=Buffer.from(req.headers.authorization??'');const expected=Buffer.from(`Bearer ${secret}`);
    if(sent.length!==expected.length||!timingSafeEqual(sent,expected))return reply(401,{error:'Unauthorized'});
    if(req.method==='GET'&&req.url==='/v1/usage')return reply(200,{...state.snapshot,pushConfigured:!!push?.configured});
    if(req.method==='DELETE'&&req.url==='/v1/devices'){
      let body='';try{
        for await(const chunk of req){body+=chunk;if(body.length>8192)return reply(413,{error:'Payload too large'});}
        const {tokens}=JSON.parse(body);
        if(!Array.isArray(tokens)||tokens.length>2||tokens.some(t=>typeof t!=='string'||!/^[a-f0-9]{64,512}$/i.test(t)))return reply(400,{error:'Invalid devices'});
        state.devices=state.devices.filter(d=>!tokens.includes(d.token));await persist();return reply(200,{removed:true});
      }catch{return reply(400,{error:'Invalid devices'});}
    }
    if(req.method==='POST'&&req.url==='/v1/devices'){
      let body='';try{
        for await(const chunk of req){body+=chunk;if(body.length>8192)return reply(413,{error:'Payload too large'});}
        const device=JSON.parse(body);
        if(!/^[a-f0-9]{64,512}$/i.test(device.token??'')||!['alerts','widgets'].includes(device.kind)||!['sandbox','production'].includes(device.environment))return reply(400,{error:'Invalid device'});
        const existing=state.devices.find(d=>d.token===device.token&&d.kind===device.kind);
        if(!existing&&state.devices.length>=16)return reply(409,{error:'Device limit reached'});
        state.devices=state.devices.filter(d=>!(d.token===device.token&&d.kind===device.kind));
        state.devices.push({token:device.token,kind:device.kind,environment:device.environment});await persist();
        return reply(200,{registered:true,pushConfigured:!!push?.configured});
      }catch{return reply(400,{error:'Invalid registration'});}
    }
    return reply(404,{error:'Not found'});
  });
  server.requestTimeout=10000;server.headersTimeout=10000;
  return {server,poll,getSnapshot:()=>structuredClone(state.snapshot)};
}

if(process.argv[1]&&resolve(process.argv[1])===fileURLToPath(import.meta.url)){
  const push=new APNs({teamId:process.env.APNS_TEAM_ID,keyId:process.env.APNS_KEY_ID,keyPath:process.env.APNS_KEY_PATH,bundleId:process.env.APNS_BUNDLE_ID});
  if(push.configured)await push.jwt();
  const bridge=await createBridge({directory:process.env.DATA_DIR||'/data/bridge',secret:process.env.BRIDGE_TOKEN,
    providers:(process.env.PROVIDERS||'claude,codex').split(',').map(p=>p.trim()).filter(Boolean),push});
  bridge.server.listen(Number(process.env.PORT||8080),process.env.HOST||'127.0.0.1');
  bridge.poll().catch(()=>console.error('Usage check failed'));
  const timer=setInterval(()=>bridge.poll().catch(()=>console.error('Usage check failed')),120000);
  for(const sig of ['SIGTERM','SIGINT'])process.on(sig,()=>{clearInterval(timer);bridge.server.close(()=>process.exit(0));});
}
