import { spawn } from 'node:child_process';

export function ask(executable, args, messages, matches, { timeout = 25000, env = process.env } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(executable, args, {env, stdio: ['pipe', 'pipe', 'ignore']});
    let buffer = '', done = false;
    const timer = setTimeout(() => finish(new Error('Usage request timed out')), timeout);
    const finish = (error, value) => {
      if (done) return; done = true; clearTimeout(timer);
      child.stdin.destroy(); child.stdout.destroy(); child.kill('SIGTERM');
      const killTimer = setTimeout(() => child.kill('SIGKILL'), 1500); killTimer.unref();
      error ? reject(error) : resolve(value);
    };
    child.on('error', error => finish(error));
    child.on('exit', () => { if (!done) finish(new Error('No usage reply')); });
    child.stdin.on('error', () => {});
    child.stdout.on('data', data => {
      buffer += data;
      if (buffer.length > 2_000_000) return finish(new Error('Usage reply exceeded size limit'));
      let end;
      while ((end = buffer.indexOf('\n')) !== -1) {
        const line = buffer.slice(0, end); buffer = buffer.slice(end + 1);
        let event; try {event = JSON.parse(line);} catch {continue;}
        const result = matches(event); if (result !== undefined) {finish(null, result);break;}
      }
    });
    child.stdin.write(messages.map(m => JSON.stringify(m)).join('\n') + '\n');
  });
}

function quota(id, label, percent, reset, durationSeconds) {
  const time = typeof reset === 'number' ? reset * 1000 : Date.parse(reset);
  if (typeof percent !== 'number' || !Number.isFinite(percent) || percent < 0 || percent > 100 || !Number.isFinite(time)) return null;
  return {id, label, usedPercent:percent, resetsAt:new Date(time).toISOString(), durationSeconds};
}
export function normalizeClaude(reply) {
  const r = reply?.rate_limits;
  if (!r) throw new Error('Claude usage unavailable; sign in on the bridge');
  const windows = [quota('fiveHour','5h',r.five_hour?.utilization,r.five_hour?.resets_at,18000),
    quota('weekly','Week',r.seven_day?.utilization,r.seven_day?.resets_at,604800)].filter(Boolean);
  if (!windows.length) throw new Error('Claude returned no current limits');
  return windows;
}
export function normalizeCodex(reply) {
  const r = reply?.rateLimits;
  if (!r) throw new Error('Codex usage unavailable; sign in on the bridge');
  const windows = [r.primary,r.secondary].filter(Boolean).map(w => {
    const minutes = w.windowDurationMins;
    if (typeof minutes !== 'number' || minutes <= 0) return null;
    return quota(minutes >= 1440 ? 'weekly':'fiveHour',minutes >= 1440 ? 'Week':'5h',w.usedPercent,w.resetsAt,minutes * 60);
  }).filter(Boolean);
  if (!windows.length) throw new Error('Codex returned no current limits');
  return windows;
}
export async function collect(id, env = process.env) {
  if (id === 'claude') {
    const reply = await ask(env.CLAUDE_BIN || 'claude', ['-p','--input-format','stream-json','--output-format','stream-json','--verbose',
      '--strict-mcp-config','--setting-sources','','--no-session-persistence'], [
      {type:'control_request',request_id:'init',request:{subtype:'initialize'}},
      {type:'control_request',request_id:'usage',request:{subtype:'get_usage'}}],
      e => e.response?.request_id === 'usage' ? e.response.response ?? {} : undefined, {env});
    return normalizeClaude(reply);
  }
  if (id === 'codex') {
    const reply = await ask(env.CODEX_BIN || 'codex', ['app-server'], [
      {id:1,method:'initialize',params:{clientInfo:{name:'usage-bar-bridge',version:'1.0'}}},
      {method:'initialized'}, {id:2,method:'account/rateLimits/read'}],e => e.id === 2 ? e.result ?? {} : undefined, {env});
    return normalizeCodex(reply);
  }
  throw new Error('Unknown provider');
}
export function eligibleAlerts(provider, now = Date.now()) {
  if (provider.status !== 'ok' || !provider.updatedAt || now - Date.parse(provider.updatedAt) > 5 * 60_000 || Date.parse(provider.updatedAt) > now + 30_000) return [];
  return provider.windows.filter(w => {
    const left = Date.parse(w.resetsAt) - now;
    const lead = w.id === 'weekly' ? 86400000 : 3600000;
    return Number.isFinite(left) && left > 0 && left <= lead && w.usedPercent < 100 && w.usedPercent >= 0;
  });
}
