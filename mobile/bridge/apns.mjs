import http2 from 'node:http2';
import { createPrivateKey, sign, randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';

export class APNs {
  constructor({teamId,keyId,keyPath,bundleId}) { Object.assign(this,{teamId,keyId,keyPath,bundleId}); }
  get configured() {return !!(this.teamId && this.keyId && this.keyPath && this.bundleId);}
  async jwt() {
    if (this.cached && Date.now() - this.cached.at < 3000000) return this.cached.token;
    const enc = x => Buffer.from(JSON.stringify(x)).toString('base64url');
    const value = `${enc({alg:'ES256',kid:this.keyId})}.${enc({iss:this.teamId,iat:Math.floor(Date.now()/1000)})}`;
    const key = createPrivateKey(await readFile(this.keyPath));
    const token = `${value}.${sign('sha256',Buffer.from(value),{key,dsaEncoding:'ieee-p1363'}).toString('base64url')}`;
    this.cached = {token,at:Date.now()}; return token;
  }
  async send(device,payload,{widget=false,id=randomUUID(),collapseId}={}) {
    if (!this.configured) return {status:0,reason:'Push is not configured',definitive:true};
    const jwt = await this.jwt();
    const host = device.environment === 'production' ? 'https://api.push.apple.com' : 'https://api.sandbox.push.apple.com';
    return new Promise(resolve => {
      const client = http2.connect(host); let complete = false, body = '', status=0;
      const finish = result => {if(complete)return;complete=true;clearTimeout(timer);client.destroy();resolve(result);};
      const timer = setTimeout(()=>finish({status:0,reason:'APNs outcome unknown',definitive:false}),10000);
      client.on('error',()=>finish({status:0,reason:'APNs connection failed',definitive:false}));
      const req = client.request({':method':'POST',':path':`/3/device/${device.token}`,
        authorization:`bearer ${jwt}`,'content-type':'application/json','apns-topic':widget ? `${this.bundleId}.push-type.widgets` : this.bundleId,
        'apns-push-type':widget?'widgets':'alert','apns-priority':widget?'5':'10','apns-id':id,
        'apns-expiration':String(Math.floor(Date.now()/1000)+300),...(collapseId?{'apns-collapse-id':collapseId}: {})});
      req.on('response',headers=>{status=Number(headers[':status']);});
      req.on('data',d=>{if(body.length<4096)body+=d;});
      req.on('error',()=>finish({status:0,reason:'APNs outcome unknown',definitive:false}));
      req.on('end',()=>{let reason;try{reason=JSON.parse(body).reason;}catch{}finish({status,reason,definitive:true});});
      req.end(JSON.stringify(payload));
    });
  }
}
